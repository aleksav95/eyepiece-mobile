// The code exchange against the CPace draft's vectors (draft-irtf-cfrg-cpace-21, B.1), and what the
// phone does with a wrong answer. A whole setup runs against the goggles' own program
// (README, "Test without Xcode or goggles").
import CryptoKit
import Foundation
import Testing
import TinkerglassCore
@testable import TinkerglassNet

private func bytes(_ s: String) -> [UInt8] { SetupExchange.unhex(s)! }
private typealias Secret = Curve25519.KeyAgreement.PrivateKey

@Suite struct CPaceVectors {
    let sid = bytes("7e4b4791d6a8ef019b936c79fb7f2c57")
    let g = "d04bf6d41f6a289632a2e929fa29bebd51092512a7829fdde7d314b62f05a73f"
    let ya = "1d13c89278cdadd826f6d8d7f887701430f8380ddc17611cdd6dc989ce0c9f32"
    let yb = "248cccf6d5cdc3646f0ad593f9e6cef4e69d4945f8372e623512ecea32185623"
    let k = "5b067effbdc0b2a0e1d907b21ebb25cfedb96a852179a847c37e43ee71322c6b"

    @Test func generatorPointsAndKey() throws {
        let gen = SetupExchange.generator(password: Array("Password".utf8), context: bytes("0b415f696e69746961746f720b425f726573706f6e646572"), sid: sid)
        #expect(SetupExchange.hex(gen) == g)
        let a = try Secret(rawRepresentation: bytes("21b4f4bd9e64ed355c3eb676a28ebedaf6d8f17bdc365995b319097153044080"))
        let b = try Secret(rawRepresentation: bytes("848b0779ff415f0af4ea14df9dd1d3c29ac41d836c7808896c4eba19c51ac40a"))
        #expect(SetupExchange.multiply(a, gen).map(SetupExchange.hex) == ya)
        #expect(SetupExchange.multiply(b, gen).map(SetupExchange.hex) == yb)
        #expect(SetupExchange.multiply(a, bytes(yb)).map(SetupExchange.hex) == k)
        let isk = SetupExchange.sessionKey(sid: sid, shared: Data(bytes(k)), ya: Data(bytes(ya)), ada: "ADa", yb: Data(bytes(yb)), adb: "ADb")
        #expect(SetupExchange.hex(isk) == "6e19b875f7a561d6b3ca3dbb9ef42ac55de3e717881018204b8922b4d5e53bb2aa82c300bea7b65d2b671da71922ddf6472301b79bc270adfa8bf413285f2263")
    }

    @Test func lowOrderPointsEndIt() {
        for u in [String(repeating: "00", count: 32), "01" + String(repeating: "00", count: 31), "ec" + String(repeating: "ff", count: 30) + "7f",
                  "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800", "5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157"] {
            #expect(SetupExchange.multiply(Secret(), bytes(u)) == nil, "\(u)")
        }
    }
}

@Suite struct SetupLines {
    let hello = "TGNS 1 7e4b4791d6a8ef019b936c79fb7f2c57 join"

    @Test func greetings() throws {
        #expect(try SetupExchange(greeting: hello, code: "123456").lastFailure == "join")
        #expect(try SetupExchange(greeting: "TGNS 1 7e4b4791d6a8ef019b936c79fb7f2c57 -", code: "123456").lastFailure == nil)
        for bad in ["", "HTTP/1.1 400", "TGNS 2 7e4b4791d6a8ef019b936c79fb7f2c57 -", "TGNS 1 7e4b -", "TGNS 1 7e4b4791d6a8ef019b936c79fb7f2c5g -"] {
            #expect(throws: SetupExchange.Failure.notTheGoggles) { try SetupExchange(greeting: bad, code: "123456") }
        }
    }

    @Test func nothingIsSentWithoutTheGogglesProof() throws {
        var x = try SetupExchange(greeting: hello, code: "123456")
        #expect(throws: SetupExchange.Failure.wrongCode) { try x.networkLine(name: "Home", password: "secret password") }
        let point = SetupExchange.hex(Secret().publicKey.rawRepresentation)
        #expect(throws: SetupExchange.Failure.wrongCode) { try x.check(reply: point + " " + String(repeating: "00", count: 32)) }
        #expect(throws: SetupExchange.Failure.notTheGoggles) { try x.check(reply: String(repeating: "00", count: 32) + " " + String(repeating: "00", count: 32)) }
        #expect(throws: SetupExchange.Failure.wrongCode) { try x.networkLine(name: "Home", password: "secret password") }
    }

    @Test func nobodyThere() async {
        await #expect(throws: NetworkSetup.Failure.unreachable("connection refused")) {
            try await NetworkSetup(endpoint: .init(host: "127.0.0.1", port: 9)).send(name: "Home", password: "", code: "123456")
        }
    }
}
