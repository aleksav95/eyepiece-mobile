// When to try again after a stream ends, as the Android client does: at most 3 attempts in a row,
// after 1, 2 and 4 s; a session that delivered video starts the count again. A DONE from the bridge
// that names a reason the user must act on (another viewer, a stopped cast) is not retried.
import Foundation

public struct ReconnectPolicy {
    public let delays: [TimeInterval]
    public private(set) var attempt = 0

    public init(delays: [TimeInterval] = [1, 2, 4]) { self.delays = delays }

    /// The session that just ended delivered video: the next failure is the first again.
    public mutating func sessionDeliveredVideo() { attempt = 0 }

    /// The delay before the next attempt, or nil when it is time to give up and ask the user.
    public mutating func nextDelay() -> TimeInterval? {
        guard attempt < delays.count else { return nil }
        defer { attempt += 1 }
        return delays[attempt]
    }

    public mutating func reset() { attempt = 0 }
}

/// What the user sees when a stream cannot start or ends, with what to do about it.
public enum Problem {
    /// DONE reasons of mods/screencast/bridge/screencast_bridge.c that another attempt cannot fix.
    public static func isFinal(_ reason: String) -> Bool {
        let r = reason.lowercased()
        return r.contains("already casting") || r.contains("the bridge was stopped") || r.contains("speaks protocol")
            || r.contains("unsupported request") || r.contains("nv12")
    }

    public static func explain(_ reason: String) -> String {
        let r = reason.lowercased()
        if r.contains("already casting") {
            return "Another device is already watching. Screen Cast streams to one viewer at a time: close it there first."
        }
        if r.contains("the bridge was stopped") {
            return "Screen Cast was switched off on the goggles."
        }
        if r.contains("speaks protocol") {
            return "This app and the goggles' Screen Cast speak different protocol versions: update one of them. (\(reason))"
        }
        if r.contains("refused") {
            return "The goggles are not streaming. On the goggles: More → tinkerglass → Mods → Network on, then Screen Cast on."
        }
        if r.contains("timed out") || r.contains("no answer") || r.contains("unreachable") || r.contains("no route") {
            return "No answer from the goggles. Join this phone to the goggles' Wi-Fi (or the network they joined), and check the address."
        }
        if r.contains("local network") || r.contains("denied") || r.contains("policy") {
            return "iOS blocked the connection. Allow Local Network for this app in Settings → Privacy & Security → Local Network."
        }
        if r.contains("nv12") {
            return "The goggles sent raw camera frames; this app plays the H.264 liveview only."
        }
        return reason
    }
}
