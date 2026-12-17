// A VideoToolbox decoder for checking a stream without a screen (tests, tgcast-check): decodes
// each sample buffer and reports the picture size and the time it took. The app itself lets the
// display layer decode (DisplayRenderer).
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

public final class FrameDecoder {
    public struct Output {
        public var width: Int
        public var height: Int
        public var decodeMicros: UInt64
    }

    private var session: VTDecompressionSession?
    private var sessionFormat: CMVideoFormatDescription?
    public private(set) var decoded = 0
    public private(set) var failed = 0

    public init() {}

    deinit { invalidate() }

    public func invalidate() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        sessionFormat = nil
    }

    /// Decodes one frame synchronously; nil when the decoder produced no picture for it.
    public func decode(_ sample: CMSampleBuffer) throws -> Output? {
        guard let format = CMSampleBufferGetFormatDescription(sample) else { return nil }
        if session == nil || sessionFormat.map({ !CMFormatDescriptionEqual($0, otherFormatDescription: format) }) ?? true {
            invalidate()
            let attrs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            var s: VTDecompressionSession?
            let status = VTDecompressionSessionCreate(
                allocator: kCFAllocatorDefault, formatDescription: format, decoderSpecification: nil,
                imageBufferAttributes: attrs as CFDictionary, outputCallback: nil, decompressionSessionOut: &s)
            guard status == noErr, let s else { throw VideoError.decoder(status) }
            session = s
            sessionFormat = format
        }
        let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var out: Output?
        var callbackStatus: OSStatus = noErr
        let status = VTDecompressionSessionDecodeFrame(session!, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            status, _, image, _, _ in
            callbackStatus = status
            guard status == noErr, let image else { return }
            out = Output(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image), decodeMicros: 0)
        }
        if status != noErr || callbackStatus != noErr {
            failed += 1
            throw VideoError.decoder(status != noErr ? status : callbackStatus)
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session!)
        if out != nil {
            decoded += 1
            out!.decodeMicros = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1000
        }
        return out
    }
}
