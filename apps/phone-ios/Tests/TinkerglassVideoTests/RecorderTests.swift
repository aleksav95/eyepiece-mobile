// Records the fixtures with ClipRecorder and reads the MP4 back with AVFoundation: every frame is
// there, at its size and timing, and decodes.
import AVFoundation
import CoreMedia
import Foundation
import Testing
import TinkerglassCore
@testable import TinkerglassVideo

private func tempClip() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("tg-test-\(UUID().uuidString).mp4")
}

private func finish(_ r: ClipRecorder) async -> Result<URL, ClipRecorder.Failure> {
    await withCheckedContinuation { c in r.finish { c.resume(returning: $0) } }
}

/// How many of a clip's frames decode, its size and its duration.
private func readBack(_ url: URL) async throws -> (decoded: Int, size: CGSize, seconds: Double) {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let size = try await track.load(.naturalSize)
    let seconds = try await asset.load(.duration).seconds
    let reader = try AVAssetReader(asset: asset)
    let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
    ])
    reader.add(out)
    #expect(reader.startReading())
    var decoded = 0
    while let s = out.copyNextSampleBuffer() { if CMSampleBufferGetImageBuffer(s) != nil { decoded += 1 } }
    #expect(reader.status == .completed)
    return (decoded, size, seconds)
}

@Suite struct Recording {
    @Test func writesEveryFrameWithoutReencoding() async throws {
        let url = tempClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let r = ClipRecorder(url: url)
        var outcomes = [ClipRecorder.Outcome]()
        for au in units(try fixture("liveview-320x240")) { outcomes.append(try r.append(au)) }
        #expect(outcomes.allSatisfy { $0 == .written })
        #expect(r.frames == 30)
        #expect(abs(r.seconds - 29 * 0.033333) < 0.001)

        let clip = try await finish(r).get()
        let back = try await readBack(clip)
        #expect(back.decoded == 30)
        #expect(back.size == CGSize(width: 320, height: 240))
        // 30 frames of 1/30 s: the last one lasts as long as the one before it
        #expect(abs(back.seconds - 1.0) < 0.01)
    }

    @Test func startsAtTheNextKeyFrame() async throws {
        let url = tempClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let r = ClipRecorder(url: url)
        let u = units(try fixture("liveview-320x240"))
        for au in u[3..<10] { #expect(try r.append(au) == .waiting) }
        for au in u[10...] { #expect(try r.append(au) == .written) }
        #expect(r.frames == 20)
        let back = try await readBack(try await finish(r).get())
        #expect(back.decoded == 20)
    }

    @Test func aNewSizeAsksForANewClip() async throws {
        let first = tempClip(), second = tempClip()
        defer { try? FileManager.default.removeItem(at: first); try? FileManager.default.removeItem(at: second) }
        var r = ClipRecorder(url: first)
        var clips = [URL]()
        for au in units(try fixture("two-sizes")) {
            if try r.append(au) == .formatChanged {
                clips.append(try await finish(r).get())
                r = ClipRecorder(url: second)
                #expect(try r.append(au) == .written)
            }
        }
        clips.append(try await finish(r).get())
        #expect(clips.count == 2)
        let a = try await readBack(clips[0]), b = try await readBack(clips[1])
        #expect(a.decoded == 30 && a.size == CGSize(width: 320, height: 240))
        #expect(b.decoded == 10 && b.size == CGSize(width: 256, height: 144))
    }

    @Test func aGapWaitsForTheNextKeyFrame() async throws {
        let url = tempClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let r = ClipRecorder(url: url)
        var u = units(try fixture("liveview-320x240"))
        u[5].ptsMicros = u[4].ptsMicros // time stands still: unit 5 is skipped, 6...9 wait for unit 10
        var written = 0
        for au in u where try r.append(au) == .written { written += 1 }
        #expect(written == 25)
        #expect(r.skipped == 1)
        #expect(try await readBack(try await finish(r).get()).decoded == 25)
    }

    @Test func nothingRecordedLeavesNoFile() async throws {
        let url = tempClip()
        let r = ClipRecorder(url: url)
        for au in units(try fixture("liveview-320x240"))[1..<10] { _ = try r.append(au) }
        guard case .failure(.empty) = await finish(r) else { Issue.record("expected .empty"); return }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
