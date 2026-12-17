// H.264 Annex-B framing for the liveview: each FRAM record carries one access unit; an IDR frame
// comes with its SPS and PPS in front (bridge.h). VideoToolbox wants AVCC instead: each NAL unit
// prefixed with its 4-byte length, and the parameter sets in the format description.
import Foundation

public enum H264 {
    public enum NalType: UInt8 {
        case slice = 1, idr = 5, sei = 6, sps = 7, pps = 8, aud = 9
    }

    /// The NAL units of an Annex-B access unit (3- or 4-byte start codes), without start codes.
    /// Trailing zero bytes of a unit (the leading zero of a following 4-byte start code) are trimmed.
    public static func nalUnits(_ au: [UInt8]) -> [ArraySlice<UInt8>] {
        var units = [ArraySlice<UInt8>]()
        let n = au.count
        var i = 0
        var start = -1
        while i + 2 < n {
            if au[i] == 0 && au[i + 1] == 0 && au[i + 2] == 1 {
                if start >= 0 { units.append(trimmed(au[start..<i])) }
                i += 3
                start = i
            } else {
                i += 1
            }
        }
        if start >= 0 && start < n { units.append(trimmed(au[start..<n])) }
        return units.filter { !$0.isEmpty }
    }

    private static func trimmed(_ s: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var end = s.endIndex
        while end > s.startIndex && s[end - 1] == 0 { end -= 1 }
        return s[s.startIndex..<end]
    }

    public static func type(_ nal: ArraySlice<UInt8>) -> UInt8 { (nal.first ?? 0) & 0x1f }

    public struct ParameterSets: Equatable, Sendable {
        public var sps: [UInt8]
        public var pps: [UInt8]
        public init(sps: [UInt8], pps: [UInt8]) { self.sps = sps; self.pps = pps }
    }

    /// The SPS and PPS an access unit carries (a key frame of the liveview does), or nil.
    public static func parameterSets(_ au: [UInt8]) -> ParameterSets? {
        var sps: [UInt8]?, pps: [UInt8]?
        for nal in nalUnits(au) {
            switch type(nal) {
            case NalType.sps.rawValue where sps == nil: sps = Array(nal)
            case NalType.pps.rawValue where pps == nil: pps = Array(nal)
            default: break
            }
        }
        guard let s = sps, let p = pps else { return nil }
        return ParameterSets(sps: s, pps: p)
    }

    /// Whether the access unit holds an IDR slice: a point to start or resume decoding at.
    public static func isKeyFrame(_ au: [UInt8]) -> Bool {
        nalUnits(au).contains { type($0) == NalType.idr.rawValue }
    }

    /// The access unit as AVCC (4-byte big-endian lengths), with the NAL units a sample buffer
    /// must not carry left out: SPS and PPS (they live in the format description) and AUDs.
    public static func avcc(_ au: [UInt8]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(au.count + 16)
        for nal in nalUnits(au) {
            let t = type(nal)
            if t == NalType.sps.rawValue || t == NalType.pps.rawValue || t == NalType.aud.rawValue { continue }
            out.appendBE(UInt32(nal.count))
            out.append(contentsOf: nal)
        }
        return out
    }

    /// Splits a recorded Annex-B stream (`tg screencast --out`, an encoder's output) into access
    /// units: a new one starts at an AUD, or at an SPS or a first slice (first_mb_in_slice 0)
    /// after a slice. The bridge sends units already split; this is for files.
    public static func accessUnits(inStream data: [UInt8]) -> [[UInt8]] {
        var units = [[UInt8]](), current = [UInt8](), sawSlice = false
        for nal in nalUnits(data) {
            let t = type(nal)
            let firstSlice = (t == NalType.slice.rawValue || t == NalType.idr.rawValue)
                && nal.count > 1 && nal[nal.startIndex + 1] & 0x80 != 0
            if !current.isEmpty && (t == NalType.aud.rawValue || (sawSlice && (t == NalType.sps.rawValue || firstSlice))) {
                units.append(current)
                current = []
                sawSlice = false
            }
            current += [0, 0, 0, 1] + nal
            if t == NalType.slice.rawValue || t == NalType.idr.rawValue { sawSlice = true }
        }
        if !current.isEmpty { units.append(current) }
        return units
    }
}
