// Screen Cast's wire format, as mods/screencast/bridge/bridge.h defines it and
// mods/screencast/web/wire.ts implements it for the PC: records of a 4-byte big-endian length
// (counting the tag and the body, not itself) and a payload that starts with a 4-byte ASCII tag;
// integers big-endian.
import Foundation

public enum Wire {
    /// SCREENCAST_VERSION in bridge.h. The bridge answers a HELO of another version with DONE.
    public static let version: UInt32 = 5
    /// contract/device.json limits.screencast_record_max: the longest record either side accepts.
    public static let maxRecord = 16_777_216
    public static let heloBody = 20
    public static let infoBody = 24
    public static let statBody = 52

    public enum PixelFormat: UInt32, Sendable {
        /// pixfmt 0 in a HELO: the bridge's default, the liveview (H.264).
        case bridgeDefault = 0
        /// The goggles' own encoded liveview: drone video with the OSD, Annex-B H.264.
        case h264 = 1
        /// The drone's camera picture as raw NV12 (needs scale 4 over the network; not used here).
        case nv12 = 2
    }

    public static func record(_ tag: String, _ body: [UInt8]) -> [UInt8] {
        precondition(tag.utf8.count == 4, "a tag is 4 ASCII bytes")
        var out = [UInt8]()
        out.reserveCapacity(8 + body.count)
        out.appendBE(UInt32(4 + body.count))
        out.append(contentsOf: Array(tag.utf8))
        out.append(contentsOf: body)
        return out
    }

    /// HELO: u32 version, u32 nonce, u32 pixfmt, u32 scale, u32 fps. With the liveview, scale and
    /// fps must be 0 (the stream has the size and rate the goggles encode at).
    public static func hello(nonce: UInt32, pixelFormat: PixelFormat = .h264, scale: UInt32 = 0, fps: UInt32 = 0) -> [UInt8] {
        var b = [UInt8]()
        b.appendBE(version)
        b.appendBE(nonce)
        b.appendBE(pixelFormat.rawValue)
        b.appendBE(scale)
        b.appendBE(fps)
        return record("HELO", b)
    }

    /// PING: u64 pc_us. The bridge answers PONG with the same value and its own clock.
    public static func ping(pcMicros: UInt64) -> [UInt8] {
        var b = [UInt8]()
        b.appendBE(pcMicros)
        return record("PING", b)
    }

    /// QUIT: the viewer leaves; the bridge ends this session (and keeps serving others).
    public static func quit() -> [UInt8] { record("QUIT", []) }

    /// A random, non-zero session nonce. The reader keeps only what answers it.
    public static func newNonce() -> UInt32 {
        var n: UInt32 = 0
        while n == 0 { n = UInt32.random(in: .min ... .max) }
        return n
    }
}

/// INFO: what the bridge actually sends (size and rate of the stream, the format).
public struct StreamInfo: Equatable, Sendable {
    public var version: UInt32
    public var width: UInt32
    public var height: UInt32
    public var fps: UInt32
    public var pixelFormat: UInt32
    public init(version: UInt32, width: UInt32, height: UInt32, fps: UInt32, pixelFormat: UInt32) {
        self.version = version; self.width = width; self.height = height; self.fps = fps; self.pixelFormat = pixelFormat
    }
}

/// STAT: the bridge's counters over one interval (about a second).
public struct BridgeStat: Equatable, Sendable {
    /// The bridge's clock when the counters were read, µs.
    public var deviceMicros: UInt64
    public var intervalMs: UInt32
    /// Frames the source made (MDC callbacks).
    public var inFrames: UInt32
    public var sent: UInt32
    /// Frames the bridge threw away or skipped.
    public var dropped: UInt32
    /// Frames waiting in the bridge when the record was made.
    public var queue: UInt32
    public var bytes: UInt32
    public var minFrame: UInt32
    public var maxFrame: UInt32
    public var keys: UInt32
    /// Mean time from a frame's pts to the end of its socket write, µs (not delivery).
    public var lagMicros: UInt32
    public var writeMaxMicros: UInt32
}

public enum Incoming: Equatable, Sendable {
    case info(StreamInfo)
    /// One Annex-B access unit of the liveview (H.264), stamped with the bridge's clock.
    case frame(ptsMicros: UInt64, seq: UInt32, data: [UInt8])
    case pong(pcMicros: UInt64, deviceMicros: UInt64)
    case stat(BridgeStat)
    case done(reason: String)
}

public struct WireError: Error, Equatable, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// The bridge's records, starting at the INFO that answers this session's HELO. Bytes before it
/// (an earlier session's, or a stale answer) are skipped and counted, as wire.ts's Reader does.
public final class RecordReader {
    public private(set) var skipped = 0
    private var buffer = [UInt8]()
    private var head = 0
    private var synced = false
    private var fresh = true
    private let magic: [UInt8]
    private let doneBeforeInfo: Bool

    /// `doneBeforeInfo`: a DONE at the very start of the stream is ours (the bridge refuses a HELO
    /// with DONE and no INFO). Right for a new TCP connection, which carries no earlier session's
    /// bytes; not for the USB interface, which may.
    public init(nonce: UInt32, doneBeforeInfo: Bool = true) {
        self.doneBeforeInfo = doneBeforeInfo
        // length prefix, tag, version, nonce: the first 16 bytes of the INFO we wait for
        var m = [UInt8]()
        m.appendBE(UInt32(4 + Wire.infoBody))
        m.append(contentsOf: Array("INFO".utf8))
        m.appendBE(Wire.version)
        m.appendBE(nonce)
        magic = m
    }

    private var available: Int { buffer.count - head }

    private func compact() {
        if head > 0 && (head >= 1 << 20 || head * 2 >= buffer.count) {
            buffer.removeSubrange(0..<head)
            head = 0
        }
    }

    private func sync() -> Bool {
        let m = magic
        var i = head
        while i + m.count <= buffer.count {
            if buffer[i] == m[0] {
                var j = 1
                while j < m.count && buffer[i + j] == m[j] { j += 1 }
                if j == m.count {
                    skipped += i - head
                    head = i
                    return true
                }
            }
            i += 1
        }
        // keep what could be the start of a magic split across reads
        let keep = min(available, m.count - 1)
        skipped += available - keep
        head = buffer.count - keep
        compact()
        return false
    }

    private enum Leading { case done(String), incomplete, other }

    /// Whether the stream starts with a DONE record (complete, not yet, or something else).
    private func leadingDone() -> Leading {
        guard available >= 8 else { return .incomplete }
        var n = Int(u32(head))
        var tag = String(decoding: buffer[(head + 4)..<(head + 8)], as: UTF8.self)
        // a PONG may come first (the PING went out before the HELO): ours, skip it
        if tag == "PONG" && n == 4 + 16 {
            guard available >= 4 + n + 8 else { return .incomplete }
            skipped += 4 + n
            head += 4 + n
            n = Int(u32(head))
            tag = String(decoding: buffer[(head + 4)..<(head + 8)], as: UTF8.self)
        }
        guard tag == "DONE", n >= 4, n <= 4096 else { return .other }
        guard available >= 4 + n else { return .incomplete }
        let reason = String(decoding: buffer[(head + 8)..<(head + 4 + n)], as: UTF8.self)
        head += 4 + n
        compact()
        return .done(reason)
    }

    private func u32(_ at: Int) -> UInt32 {
        UInt32(buffer[at]) << 24 | UInt32(buffer[at + 1]) << 16 | UInt32(buffer[at + 2]) << 8 | UInt32(buffer[at + 3])
    }

    private func u64(_ at: Int) -> UInt64 { UInt64(u32(at)) << 32 | UInt64(u32(at + 4)) }

    /// Adds bytes from the socket; returns every complete record they finish, in order.
    public func push<S: Sequence>(_ bytes: S) throws -> [Incoming] where S.Element == UInt8 {
        buffer.append(contentsOf: bytes)
        if !synced {
            if doneBeforeInfo && fresh {
                switch leadingDone() {
                case .done(let reason): return [.done(reason: reason)]
                case .incomplete: return []
                case .other: fresh = false
                }
            }
            synced = sync()
            if !synced { return [] }
        }
        var out = [Incoming]()
        while available >= 8 {
            let n = Int(u32(head))
            if n < 4 || n > Wire.maxRecord { throw WireError("bogus record length \(n)") }
            if available < 4 + n { break }
            let tag = String(decoding: buffer[(head + 4)..<(head + 8)], as: UTF8.self)
            let b = head + 8, len = n - 4
            switch tag {
            case "INFO" where len >= Wire.infoBody:
                out.append(.info(StreamInfo(version: u32(b), width: u32(b + 8), height: u32(b + 12),
                                            fps: u32(b + 16), pixelFormat: u32(b + 20))))
            case "FRAM" where len >= 12:
                out.append(.frame(ptsMicros: u64(b), seq: u32(b + 8), data: Array(buffer[(b + 12)..<(b + len)])))
            case "PONG" where len >= 16:
                out.append(.pong(pcMicros: u64(b), deviceMicros: u64(b + 8)))
            case "STAT" where len >= Wire.statBody:
                out.append(.stat(BridgeStat(
                    deviceMicros: u64(b), intervalMs: u32(b + 8), inFrames: u32(b + 12), sent: u32(b + 16),
                    dropped: u32(b + 20), queue: u32(b + 24), bytes: u32(b + 28), minFrame: u32(b + 32),
                    maxFrame: u32(b + 36), keys: u32(b + 40), lagMicros: u32(b + 44), writeMaxMicros: u32(b + 48))))
            case "DONE":
                out.append(.done(reason: String(decoding: buffer[b..<(b + len)], as: UTF8.self)))
            default:
                break // unknown or short records are skipped, as the PC's reader does
            }
            head += 4 + n
        }
        compact()
        return out
    }
}

extension Array where Element == UInt8 {
    mutating func appendBE(_ v: UInt32) {
        append(UInt8(truncatingIfNeeded: v >> 24)); append(UInt8(truncatingIfNeeded: v >> 16))
        append(UInt8(truncatingIfNeeded: v >> 8)); append(UInt8(truncatingIfNeeded: v))
    }
    mutating func appendBE(_ v: UInt64) {
        appendBE(UInt32(truncatingIfNeeded: v >> 32)); appendBE(UInt32(truncatingIfNeeded: v))
    }
}
