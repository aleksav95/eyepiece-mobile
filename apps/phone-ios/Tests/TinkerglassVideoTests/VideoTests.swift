// Decodes recorded H.264 the way the app does (SampleBufferFactory) with VideoToolbox.
// Fixtures: x264, no B-frames, SPS/PPS repeated in front of every IDR (as DJI's liveview sends):
//   liveview-320x240.h264  30 frames, a key frame every 10
//   two-sizes.h264         the same, then 10 frames at 256x144 (the format changes mid-stream)
import CoreMedia
import Foundation
import Testing
import TinkerglassCore
@testable import TinkerglassVideo

func fixture(_ name: String) throws -> [UInt8] {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "h264", subdirectory: "Fixtures"))
    return Array(try Data(contentsOf: url))
}

func units(_ stream: [UInt8]) -> [AccessUnit] {
    H264.accessUnits(inStream: stream).enumerated().map { i, au in
        AccessUnit(data: au, ptsMicros: UInt64(i) * 33_333, seq: UInt32(i), isKey: H264.isKeyFrame(au), receivedMicros: 0)
    }
}

@Suite struct Decoding {
    @Test func splitsTheRecordingIntoOneUnitPerFrame() throws {
        let u = units(try fixture("liveview-320x240"))
        #expect(u.count == 30)
        #expect(u.filter(\.isKey).map(\.seq) == [0, 10, 20])
        #expect(u.allSatisfy { !$0.isKey || H264.parameterSets($0.data) != nil })
    }

    @Test func decodesEveryFrame() throws {
        let factory = SampleBufferFactory(), decoder = FrameDecoder()
        var sizes = Set<String>()
        for au in units(try fixture("liveview-320x240")) {
            let sample = try #require(try factory.sampleBuffer(au, displayImmediately: false))
            if let o = try decoder.decode(sample) { sizes.insert("\(o.width)x\(o.height)") }
        }
        #expect(decoder.decoded == 30)
        #expect(decoder.failed == 0)
        #expect(sizes == ["320x240"])
        #expect(factory.dimensions.map { "\($0.width)x\($0.height)" } == "320x240")
    }

    @Test func waitsForAKeyFrameBeforeTheFormatIsKnown() throws {
        let factory = SampleBufferFactory()
        let u = units(try fixture("liveview-320x240"))
        // joining mid-GOP: the P frames before the next IDR give no sample buffer
        for au in u[3..<10] { #expect(try factory.sampleBuffer(au) == nil) }
        #expect(try factory.sampleBuffer(u[10]) != nil)
        #expect(factory.formatChanged)
    }

    @Test func aNewSizeChangesTheFormatAndStillDecodes() throws {
        let factory = SampleBufferFactory(), decoder = FrameDecoder()
        var changes = 0, sizes = [String]()
        for au in units(try fixture("two-sizes")) {
            guard let sample = try factory.sampleBuffer(au, displayImmediately: false) else { continue }
            if factory.formatChanged { changes += 1 }
            if let o = try decoder.decode(sample) {
                let s = "\(o.width)x\(o.height)"
                if sizes.last != s { sizes.append(s) }
            }
        }
        #expect(changes == 2)
        #expect(sizes == ["320x240", "256x144"])
        #expect(decoder.decoded == 40 && decoder.failed == 0)
    }

    @Test func liveSamplesAreMarkedForImmediateDisplayAndSync() throws {
        let factory = SampleBufferFactory()
        let u = units(try fixture("liveview-320x240"))
        let key = try #require(try factory.sampleBuffer(u[0]))
        let p = try #require(try factory.sampleBuffer(u[1]))
        func attachment(_ s: CMSampleBuffer, _ k: CFString) -> Bool {
            guard let a = CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: false) as? [[CFString: Any]] else { return false }
            return (a.first?[k] as? Bool) ?? false
        }
        #expect(attachment(key, kCMSampleAttachmentKey_DisplayImmediately))
        #expect(!attachment(key, kCMSampleAttachmentKey_NotSync))
        #expect(attachment(p, kCMSampleAttachmentKey_NotSync))
        #expect(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(p)) == 0.033333)
    }
}
