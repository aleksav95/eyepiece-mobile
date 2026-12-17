// The queue between the socket and the decoder, as the Android client's AuQueue: a few access
// units at most. A key frame discards everything queued before it (the stream has no B-frames, so
// nothing after an IDR refers back). When the decoder falls behind and the queue is full, it is
// emptied and everything up to the next key frame is dropped: the picture freezes briefly instead
// of showing broken frames or drifting behind live.
import Foundation

public struct AccessUnit: Sendable, Equatable {
    public var data: [UInt8]
    public var ptsMicros: UInt64
    public var seq: UInt32
    public var isKey: Bool
    /// When it arrived on this device (monotonic µs), for the latency estimate.
    public var receivedMicros: UInt64
    public init(data: [UInt8], ptsMicros: UInt64, seq: UInt32, isKey: Bool, receivedMicros: UInt64) {
        self.data = data; self.ptsMicros = ptsMicros; self.seq = seq; self.isKey = isKey; self.receivedMicros = receivedMicros
    }
}

public struct AuQueue {
    public let capacity: Int
    public private(set) var items: [AccessUnit] = []
    /// True while units are dropped until the next key frame.
    public private(set) var waitingForKey = true
    public private(set) var dropped = 0

    public init(capacity: Int = 4) { self.capacity = max(1, capacity) }

    public var isEmpty: Bool { items.isEmpty }
    public var count: Int { items.count }

    /// Adds a unit; returns false when it was dropped.
    @discardableResult
    public mutating func push(_ au: AccessUnit) -> Bool {
        if au.isKey {
            dropped += items.count
            items.removeAll(keepingCapacity: true)
            waitingForKey = false
            items.append(au)
            return true
        }
        if waitingForKey {
            dropped += 1
            return false
        }
        if items.count >= capacity {
            dropped += items.count + 1
            items.removeAll(keepingCapacity: true)
            waitingForKey = true
            return false
        }
        items.append(au)
        return true
    }

    public mutating func pop() -> AccessUnit? {
        items.isEmpty ? nil : items.removeFirst()
    }

    /// The decoder lost its state (an error, a flush): wait for the next key frame.
    public mutating func resync() {
        dropped += items.count
        items.removeAll(keepingCapacity: true)
        waitingForKey = true
    }
}
