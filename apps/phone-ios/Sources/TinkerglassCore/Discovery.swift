// Finding the goggles (host/cli/src/discover.ts): a UDP `TGD?` to Screen Cast's discovery port;
// the bridge answers `TGD! <ipv4> <port>\n` with its TCP listener. On the hotspot the goggles are
// always 192.168.4.1. When they joined a network, their Wi-Fi chip sleeps and misses broadcasts, so
// after a second without an answer the request goes to each address of the phone's network in turn
// (a frame to the goggles' own address wakes the chip). Sending to a broadcast address needs Apple's
// multicast entitlement on iOS; unicast does not, so the sweep is what an app without it relies on.
import Foundation

public enum Discovery {
    public static let request: [UInt8] = Array("TGD?".utf8)
    /// mods/network/web/settings.ts AP_ADDRESS: the goggles' address on their own hotspot.
    public static let hotspotAddress = "192.168.4.1"
    public static let defaultStreamPort: UInt16 = 47800
    public static let defaultDiscoveryPort: UInt16 = 47801
    /// Networks of at most this many addresses are swept (a /22), as the PC does.
    public static let sweepMax: UInt32 = 1024

    public struct Endpoint: Equatable, Hashable, Sendable, CustomStringConvertible {
        public var host: String
        public var port: UInt16
        public init(host: String, port: UInt16) { self.host = host; self.port = port }
        public var description: String { "\(host):\(port)" }
    }

    /// The endpoint a reply names, or nil. With `from` (the reply's source address) only one on the
    /// responder itself: a reply naming another host could send the stream connection anywhere.
    public static func parseReply(_ bytes: [UInt8], from: String? = nil) -> Endpoint? {
        guard let text = String(bytes: bytes, encoding: .isoLatin1), text.hasPrefix("TGD! "), text.hasSuffix("\n") else { return nil }
        let parts = text.dropFirst(5).dropLast().split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 2, let addr = ipv4(String(parts[0])), let port = UInt16(parts[1]), port >= 1,
              parts[1].allSatisfy(\.isNumber) else { return nil }
        let host = dotted(addr)
        guard host == String(parts[0]) else { return nil } // no leading zeros or other spellings
        if let from, from != host { return nil }
        return Endpoint(host: host, port: port)
    }

    public static func ipv4(_ s: String) -> UInt32? {
        let p = s.split(separator: ".", omittingEmptySubsequences: false)
        guard p.count == 4 else { return nil }
        var n: UInt32 = 0
        for part in p {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isNumber), let v = UInt32(part), v <= 255 else { return nil }
            n = n << 8 | v
        }
        return n
    }

    public static func dotted(_ n: UInt32) -> String {
        "\(n >> 24 & 255).\(n >> 16 & 255).\(n >> 8 & 255).\(n & 255)"
    }

    /// The directed broadcast address of an interface, or nil for a /32.
    public static func broadcast(address: UInt32, netmask: UInt32) -> UInt32? {
        netmask == 0xffff_ffff ? nil : address | ~netmask
    }

    /// Every other host address of a network of at most `sweepMax` addresses, nearest to our own
    /// first (a DHCP pool is one range); empty for larger networks.
    public static func sweep(address: UInt32, netmask: UInt32) -> [UInt32] {
        let host = ~netmask
        guard host & (host &+ 1) == 0 else { return [] } // not a contiguous mask
        let size = UInt64(host) + 1
        guard size >= 4, size <= UInt64(sweepMax) else { return [] }
        let base = UInt64(address & netmask)
        let first = base + 1, last = base + size - 2
        let own = UInt64(address)
        var out = [UInt32]()
        out.reserveCapacity(Int(size))
        var d: UInt64 = 1
        while d < size {
            if own + d <= last { out.append(UInt32(own + d)) }
            if own >= first + d { out.append(UInt32(own - d)) }
            d += 1
        }
        return out
    }
}
