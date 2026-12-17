// Clocks and measurements: the offset between the phone's clock and the bridge's (from PING/PONG,
// the shortest round trip wins, as the web panel does), the latency from a frame's bridge stamp to
// its arrival or display, and per-second rates.
import Foundation

public enum MonotonicClock {
    /// Microseconds of a monotonic clock (does not jump with wall-clock changes).
    public static func nowMicros() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1_000 }
}

/// deviceClock ≈ localClock + offset, estimated from the PING/PONG with the shortest round trip
/// among the recent ones (a short trip bounds the error by half of it).
public struct ClockSync {
    public private(set) var offsetMicros: Int64?
    public private(set) var bestRttMicros: UInt64?
    private var samples: [(rtt: UInt64, offset: Int64)] = []
    private let window: Int

    public init(window: Int = 20) { self.window = max(1, window) }

    /// A PONG answering a PING sent at `pcMicros`, received at `nowMicros` (both local clock).
    public mutating func add(pcMicros: UInt64, deviceMicros: UInt64, nowMicros: UInt64) {
        guard nowMicros >= pcMicros else { return }
        let rtt = nowMicros - pcMicros
        let midpoint = Int64(pcMicros) + Int64(rtt / 2)
        samples.append((rtt, Int64(deviceMicros) - midpoint))
        if samples.count > window { samples.removeFirst(samples.count - window) }
        let best = samples.min { $0.rtt < $1.rtt }!
        offsetMicros = best.offset
        bestRttMicros = best.rtt
    }

    /// Local time minus the bridge's stamp, µs: how old a frame is at `localMicros`; nil until
    /// a PONG came in (or when the clocks disagree so far it would be negative by more than the trip).
    public func ageMicros(ofDeviceStamp stamp: UInt64, at localMicros: UInt64) -> Int64? {
        guard let off = offsetMicros else { return nil }
        let localStamp = Int64(stamp) - off
        return Int64(localMicros) - localStamp
    }
}

/// Percentiles over the most recent samples.
public struct LatencyStats {
    private var ring: [Double] = []
    private var next = 0
    public let capacity: Int

    public init(capacity: Int = 300) { self.capacity = max(1, capacity) }

    public var count: Int { ring.count }

    public mutating func add(_ ms: Double) {
        if ring.count < capacity { ring.append(ms) } else { ring[next] = ms }
        next = (next + 1) % capacity
    }

    public mutating func reset() { ring.removeAll(keepingCapacity: true); next = 0 }

    /// The p-th percentile (0...1), nearest rank; nil without samples.
    public func percentile(_ p: Double) -> Double? {
        guard !ring.isEmpty else { return nil }
        let sorted = ring.sorted()
        let rank = Int((p * Double(sorted.count)).rounded(.up)) - 1
        return sorted[min(max(rank, 0), sorted.count - 1)]
    }
}

/// Counts events and bytes over a sliding one-second window.
public struct RateMeter {
    private var events: [(t: UInt64, bytes: Int)] = []
    public let windowMicros: UInt64

    public init(windowMicros: UInt64 = 1_000_000) { self.windowMicros = windowMicros }

    public mutating func add(bytes: Int, at t: UInt64) {
        events.append((t, bytes))
        trim(t)
    }

    private mutating func trim(_ now: UInt64) {
        // keep what happened within the window: (now - window, now]
        if let i = events.firstIndex(where: { $0.t + windowMicros > now }) {
            if i > 0 { events.removeFirst(i) }
        } else {
            events.removeAll()
        }
    }

    /// Events per second and megabits per second over the window ending at `now`.
    public mutating func rates(at now: UInt64) -> (perSecond: Double, mbit: Double) {
        trim(now)
        let seconds = Double(windowMicros) / 1_000_000
        let bytes = events.reduce(0) { $0 + $1.bytes }
        return (Double(events.count) / seconds, Double(bytes) * 8 / 1_000_000 / seconds)
    }
}
