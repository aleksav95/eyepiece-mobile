// Turns the liveview's Annex-B access units into CMSampleBuffers: the SPS and PPS of each key
// frame make (or keep) the format description, every unit becomes AVCC in a block buffer. The
// format changes when the parameter sets do (another size, another encoder), and the decoder or
// display layer then has to start over at that key frame.
import CoreMedia
import Foundation
import TinkerglassCore

public enum VideoError: Error, CustomStringConvertible {
    case formatDescription(OSStatus)
    case blockBuffer(OSStatus)
    case sampleBuffer(OSStatus)
    case decoder(OSStatus)

    public var description: String {
        switch self {
        case .formatDescription(let s): return "the stream's SPS/PPS were refused (\(s))"
        case .blockBuffer(let s): return "could not wrap a frame (\(s))"
        case .sampleBuffer(let s): return "could not make a sample buffer (\(s))"
        case .decoder(let s): return "the H.264 decoder failed (\(s))"
        }
    }
}

public final class SampleBufferFactory {
    public private(set) var format: CMVideoFormatDescription?
    public private(set) var parameterSets: H264.ParameterSets?
    /// The format of the last sample buffer differs from the one before: a decoder must restart.
    public private(set) var formatChanged = false

    public init() {}

    public var dimensions: CMVideoDimensions? { format.map(CMVideoFormatDescriptionGetDimensions) }

    public func reset() { format = nil; parameterSets = nil; formatChanged = false }

    /// A sample buffer for the unit, or nil while no key frame has given the format yet.
    /// `displayImmediately` asks a display layer to show it as soon as it is decoded (live video).
    public func sampleBuffer(_ au: AccessUnit, displayImmediately: Bool = true) throws -> CMSampleBuffer? {
        formatChanged = false
        if au.isKey, let sets = H264.parameterSets(au.data), sets != parameterSets {
            format = try Self.makeFormat(sets)
            parameterSets = sets
            formatChanged = true
        }
        guard let format else { return nil }
        let avcc = H264.avcc(au.data)
        guard !avcc.isEmpty else { return nil }

        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: avcc.count, flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block)
        guard status == kCMBlockBufferNoErr, let block else { throw VideoError.blockBuffer(status) }
        status = avcc.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard status == kCMBlockBufferNoErr else { throw VideoError.blockBuffer(status) }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(au.ptsMicros), timescale: 1_000_000),
            decodeTimeStamp: .invalid)
        var size = avcc.count
        var sample: CMSampleBuffer?
        status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
            sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw VideoError.sampleBuffer(status) }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            if displayImmediately {
                CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                     Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
            if !au.isKey {
                CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                     Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
        }
        return sample
    }

    static func makeFormat(_ sets: H264.ParameterSets) throws -> CMVideoFormatDescription {
        var format: CMVideoFormatDescription?
        let status = sets.sps.withUnsafeBufferPointer { sps in
            sets.pps.withUnsafeBufferPointer { pps in
                let pointers = [sps.baseAddress!, pps.baseAddress!]
                let sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            }
        }
        guard status == noErr, let format else { throw VideoError.formatDescription(status) }
        return format
    }
}
