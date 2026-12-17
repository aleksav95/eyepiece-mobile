// The phone's side of the Network mod's "Set up from phone" (mods/network/README.md, "From a phone"):
// CPace over X25519 and SHA-512 (draft-irtf-cfrg-cpace-21) turns the 6-digit code shown on the goggles
// into a strong key, the goggles prove they know the code, and only then the network goes out, sealed.
// Bytes in, bytes out: NetworkSetup has the connection.
import CryptoKit
import Foundation
import TinkerglassCore

public struct SetupExchange {
    public enum Failure: Error, Equatable {
        /// What answered does not speak this protocol.
        case notTheGoggles
        /// The goggles' proof does not match: another code (or someone in between).
        case wrongCode
    }

    static let context = "tinkerglass-network-setup/1"
    static let plainBytes = 128
    public static let maxNameBytes = 32
    public static let passwordBytes = 8...63

    /// How the goggles' last try to join went, from their greeting; nil when there was none.
    public let lastFailure: String?
    private let sid: [UInt8]
    private let secret: Curve25519.KeyAgreement.PrivateKey
    private let mine: Data
    private var session: SymmetricKey?

    /// `TGNS 1 <session id> <how the last join ended, or ->`
    static func greeting(_ line: String) -> (sid: [UInt8], last: String?)? {
        let p = line.split(separator: " ", omittingEmptySubsequences: false)
        guard p.count == 4, p[0] == "TGNS", p[1] == "1", let sid = unhex(p[2]), sid.count == 16, !p[3].isEmpty else { return nil }
        return (sid, p[3] == "-" ? nil : String(p[3]))
    }

    public init(greeting line: String, code: String) throws {
        try self.init(greeting: line, code: code, secret: .init())
    }

    init(greeting line: String, code: String, secret: Curve25519.KeyAgreement.PrivateKey) throws {
        guard let g = Self.greeting(line) else { throw Failure.notTheGoggles }
        sid = g.sid
        lastFailure = g.last
        self.secret = secret
        guard let y = Self.multiply(secret, Self.generator(password: Array(code.utf8), context: Array(Self.context.utf8), sid: g.sid)) else {
            throw Failure.notTheGoggles
        }
        mine = y
    }

    public var firstLine: String { Self.hex(mine) + "\n" }

    /// `<their point> <their proof>`; throws before anything about the network has been sent.
    public mutating func check(reply line: String) throws {
        let p = line.split(separator: " ", omittingEmptySubsequences: false)
        guard p.count == 2, let theirs = Self.unhex(p[0]), theirs.count == 32, let proof = Self.unhex(p[1]), proof.count == 32,
              let shared = Self.multiply(secret, theirs) else { throw Failure.notTheGoggles }
        let key = SymmetricKey(data: Self.sessionKey(sid: sid, shared: shared, ya: mine, ada: "phone", yb: Data(theirs), adb: "goggles"))
        guard derive(key, "confirm").withUnsafeBytes({ Self.same(Array($0), proof) }) else { throw Failure.wrongCode }
        session = key
    }

    public func networkLine(name: String, password: String) throws -> String {
        guard let session else { throw Failure.wrongCode }
        let ssid = Array(name.utf8), psk = Array(password.utf8)
        guard ssid.count <= Self.maxNameBytes, psk.count <= Self.passwordBytes.upperBound else { throw Failure.notTheGoggles }
        var plain = [UInt8(ssid.count)] + ssid + [UInt8(psk.count)] + psk
        plain += [UInt8](repeating: 0, count: Self.plainBytes - plain.count)
        let box = try ChaChaPoly.seal(plain, using: derive(session, "phone"), nonce: Self.nonce)
        return Self.hex(box.ciphertext + box.tag) + "\n"
    }

    /// nil: the goggles take the network; else why not.
    public func refusal(in line: String) throws -> String? {
        guard let session, let bytes = Self.unhex(Substring(line)), bytes.count == Self.plainBytes + 16 else { throw Failure.notTheGoggles }
        let box = try ChaChaPoly.SealedBox(nonce: Self.nonce, ciphertext: bytes.prefix(Self.plainBytes), tag: bytes.suffix(16))
        let plain = try ChaChaPoly.open(box, using: derive(session, "goggles"))
        guard plain.first != 0 else { return nil }
        return String(decoding: plain.dropFirst().prefix { $0 != 0 }, as: UTF8.self)
    }

    // MARK: CPace

    static func generator(password: [UInt8], context: [UInt8], sid: [UInt8]) -> [UInt8] {
        let dsi = Array("CPace255".utf8)
        let pad = [UInt8](repeating: 0, count: max(0, 128 - 1 - (1 + password.count) - (1 + dsi.count)))
        return Curve25519Map.elligator2(Array(SHA512.hash(data: joined([dsi, password, pad, context, sid])).prefix(32)))
    }

    /// X25519; nil for a low-order point, which ends the exchange (CryptoKit refuses some of them itself).
    static func multiply(_ y: Curve25519.KeyAgreement.PrivateKey, _ u: [UInt8]) -> Data? {
        guard let point = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: u),
              let s = try? y.sharedSecretFromKeyAgreement(with: point) else { return nil }
        let out = s.withUnsafeBytes { Data($0) }
        return out.contains { $0 != 0 } ? out : nil
    }

    static func sessionKey(sid: [UInt8], shared: Data, ya: Data, ada: String, yb: Data, adb: String) -> Data {
        Data(SHA512.hash(data: joined([Array("CPace255_ISK".utf8), sid, Array(shared), Array(ya), Array(ada.utf8), Array(yb), Array(adb.utf8)])))
    }

    /// Each part after its length (one byte: all are under 128 bytes).
    private static func joined(_ parts: [[UInt8]]) -> Data { Data(parts.flatMap { [UInt8($0.count)] + $0 }) }

    private func derive(_ key: SymmetricKey, _ use: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: Data(Self.context.utf8), info: Data(use.utf8), outputByteCount: 32)
    }

    /// Each key seals one message, so the nonce is constant.
    private static let nonce = try! ChaChaPoly.Nonce(data: Data(count: 12))

    private static func same(_ a: [UInt8], _ b: [UInt8]) -> Bool { a.count == b.count && zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0 }

    static func hex(_ d: some Sequence<UInt8>) -> String { d.map { String(format: "%02x", $0) }.joined() }

    static func unhex(_ s: some StringProtocol) -> [UInt8]? {
        let c = Array(s.utf8)
        guard c.count % 2 == 0 else { return nil }
        func digit(_ b: UInt8) -> UInt8? { (48...57).contains(b) ? b - 48 : (97...102).contains(b) ? b - 87 : nil }
        var out = [UInt8]()
        for i in stride(from: 0, to: c.count, by: 2) {
            guard let h = digit(c[i]), let l = digit(c[i + 1]) else { return nil }
            out.append(h << 4 | l)
        }
        return out
    }
}
