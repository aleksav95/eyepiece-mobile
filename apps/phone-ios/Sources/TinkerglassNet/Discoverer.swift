// Finds a Screen Cast bridge (Discovery has the rules): `TGD?` to the hotspot address and each
// interface's broadcast every 250 ms, then after a second to each address of the phone's network,
// 32 every 200 ms. A BSD socket, because one socket must send to many addresses and read replies
// from any of them. On iOS the first send asks for Local Network permission; broadcasts fail
// without Apple's multicast entitlement, which is fine: the hotspot address and the sweep are unicast.
import Darwin
import Foundation
import TinkerglassCore

public final class Discoverer {
    public static let resendInterval: TimeInterval = 0.25
    public static let broadcastPhase: TimeInterval = 1
    public static let sweepBatch = 32
    public static let sweepInterval: TimeInterval = 0.2

    public struct Interface: Equatable {
        public var name: String
        public var address: UInt32
        public var netmask: UInt32
    }

    private let port: UInt16
    private let queue: DispatchQueue
    private var fd: Int32 = -1
    private var reader: DispatchSourceRead?
    private var timer: DispatchSourceTimer?
    private var startedAt = Date()
    private var deadline = Date()
    private var sweep: [UInt32] = []
    private var sweepAt = 0
    private var lastSweep = Date.distantPast
    private var lastBroadcast = Date.distantPast
    private var broadcasts: [UInt32] = []
    private var extras: [UInt32] = []
    private var done: ((Discovery.Endpoint?, String?) -> Void)?
    public private(set) var sent = 0

    public init(port: UInt16 = Discovery.defaultDiscoveryPort, queue: DispatchQueue) {
        self.port = port
        self.queue = queue
    }

    /// The phone's IPv4 interfaces that are up (Wi-Fi is en0 on an iPhone), loopback left out.
    public static func interfaces() -> [Interface] {
        var out = [Interface]()
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return out }
        defer { freeifaddrs(list) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let a = p.pointee
            guard let addr = a.ifa_addr, let mask = a.ifa_netmask, addr.pointee.sa_family == UInt8(AF_INET),
                  a.ifa_flags & UInt32(IFF_UP) != 0, a.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let nm = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let name = String(cString: a.ifa_name)
            // cellular (pdp_ip*) and VPN tunnels (utun*, ipsec*) cannot reach the goggles
            if name.hasPrefix("pdp_ip") || name.hasPrefix("utun") || name.hasPrefix("ipsec") { continue }
            out.append(Interface(name: name, address: ip, netmask: nm))
        }
        return out
    }

    /// Looks for up to `timeout` seconds; `done` runs once on the queue, with the endpoint or
    /// with nil and a reason.
    /// `extraHosts` are asked with the hotspot address (a known address of the goggles, or a test bridge).
    public func start(timeout: TimeInterval = 20, extraHosts: [String] = [],
                      done: @escaping (Discovery.Endpoint?, String?) -> Void) {
        queue.async { [self] in
            self.done = done
            extras = extraHosts.compactMap(Discovery.ipv4)
            fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { return finish(nil, "could not open a UDP socket (\(String(cString: strerror(errno))))") }
            var on: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            var local = sockaddr_in()
            local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            local.sin_family = sa_family_t(AF_INET)
            local.sin_port = 0
            local.sin_addr.s_addr = INADDR_ANY
            let bound = withUnsafePointer(to: &local) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard bound == 0 else { return finish(nil, "could not bind a UDP socket (\(String(cString: strerror(errno))))") }

            let ifs = Self.interfaces()
            broadcasts = ifs.compactMap { Discovery.broadcast(address: $0.address, netmask: $0.netmask) }
            var seen = Set<UInt32>(ifs.map(\.address))
            sweep = ifs.flatMap { Discovery.sweep(address: $0.address, netmask: $0.netmask) }.filter { seen.insert($0).inserted }

            let r = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            let socketFd = fd
            r.setEventHandler { [weak self] in self?.read() }
            r.setCancelHandler { close(socketFd) }
            r.resume()
            reader = r

            startedAt = Date()
            deadline = startedAt.addingTimeInterval(timeout)
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: 0.05)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    public func cancel() { queue.async { [self] in finish(nil, "cancelled") } }

    private func tick() {
        let now = Date()
        if now >= deadline {
            return finish(nil, sent == 0 ? "nothing could be sent: is Wi-Fi on, and Local Network allowed for this app?"
                                         : "no goggles answered. Is Screen Cast on, and is this phone on the goggles' Wi-Fi?")
        }
        if now.timeIntervalSince(lastBroadcast) >= Self.resendInterval {
            lastBroadcast = now
            if let hotspot = Discovery.ipv4(Discovery.hotspotAddress) { ask(hotspot) }
            extras.forEach(ask)
            broadcasts.forEach(ask)
        }
        if now.timeIntervalSince(startedAt) >= Self.broadcastPhase, sweepAt < sweep.count,
           now.timeIntervalSince(lastSweep) >= Self.sweepInterval {
            lastSweep = now
            let end = min(sweepAt + Self.sweepBatch, sweep.count)
            sweep[sweepAt..<end].forEach(ask)
            sweepAt = end
        }
    }

    private func ask(_ host: UInt32) {
        var to = sockaddr_in()
        to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        to.sin_family = sa_family_t(AF_INET)
        to.sin_port = port.bigEndian
        to.sin_addr.s_addr = host.bigEndian
        let n = Discovery.request.withUnsafeBytes { buf in
            withUnsafePointer(to: &to) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, buf.baseAddress, buf.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        if n > 0 { sent += 1 } // a refused broadcast (no entitlement, no route) is not an error here
    }

    private func read() {
        var buf = [UInt8](repeating: 0, count: 256)
        var from = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        while true {
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
            }
            guard n > 0 else { return }
            let source = Discovery.dotted(UInt32(bigEndian: from.sin_addr.s_addr))
            if let e = Discovery.parseReply(Array(buf[0..<n]), from: source) { return finish(e, nil) }
        }
    }

    private func finish(_ e: Discovery.Endpoint?, _ why: String?) {
        timer?.cancel(); timer = nil
        if let r = reader { r.cancel(); reader = nil } else if fd >= 0 { close(fd) } // the source closes it on cancel
        fd = -1
        let d = done
        done = nil
        d?(e, why)
    }
}
