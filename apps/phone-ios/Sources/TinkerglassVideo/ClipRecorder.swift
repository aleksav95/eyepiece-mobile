// Writes the stream to an MP4 as it arrives, without decoding or re-encoding: each access unit
// becomes a sample of the H.264 track (AVAssetWriter passthrough), so recording costs almost
// nothing and the clip is exactly the goggles' picture. A clip starts at a key frame and holds one
// format; when the parameter sets change (another size) the caller finishes it and starts another.
//
// Not thread-safe: use one recorder from one queue (the model's network queue).
import AVFoundation
import CoreMedia
import Foundation
import TinkerglassCore

public final class ClipRecorder {
    public enum Outcome: Equatable {
        /// Written to the clip.
        case written
        /// Not written: the clip waits for its first key frame, or a gap made it wait for the next one.
        case waiting
        /// The stream's format changed: finish this clip and give the unit to a new one.
        case formatChanged
    }

    public enum Failure: Error, CustomStringConvertible {
        case empty
        case writer(String)

        public var description: String {
            switch self {
            case .empty: return "nothing was recorded (no key frame arrived)"
            case .writer(let why): return "the clip could not be written: \(why)"
            }
        }
    }

    public let url: URL
    public private(set) var frames = 0
    /// Units left out because the writer was busy or time went backwards (each one makes the clip wait for a key frame).
    public private(set) var skipped = 0
    public private(set) var dimensions: CMVideoDimensions?

    private let factory = SampleBufferFactory()
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var firstPts: CMTime?
    private var lastPts: CMTime?
    private var lastStep: CMTime?
    private var waitForKey = true
    private var finished = false

    public init(url: URL) { self.url = url }

    /// How long the clip runs so far (first frame to last).
    public var seconds: Double {
        guard let a = firstPts, let b = lastPts else { return 0 }
        return (b - a).seconds
    }

    public func append(_ au: AccessUnit) throws -> Outcome {
        guard !finished else { return .waiting }
        if waitForKey {
            guard au.isKey else { return .waiting }
        }
        // A key frame with other parameter sets than this clip's: a new clip.
        if writer != nil, au.isKey, let sets = H264.parameterSets(au.data), let mine = factory.parameterSets, sets != mine {
            return .formatChanged
        }
        guard let sample = try factory.sampleBuffer(au, displayImmediately: false) else { return .waiting }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        if let last = lastPts, pts <= last {
            skipped += 1
            waitForKey = true
            return .waiting
        }

        if writer == nil { try open(format: factory.format!, at: pts) }
        guard let writer, let input else { return .waiting }
        guard writer.status == .writing else {
            throw Failure.writer(writer.error.map { "\($0)" } ?? "status \(writer.status.rawValue)")
        }
        guard input.isReadyForMoreMediaData else {
            // A missing unit breaks every frame after it until the next key frame: skip to that.
            skipped += 1
            waitForKey = true
            return .waiting
        }
        guard input.append(sample) else {
            throw Failure.writer(writer.error.map { "\($0)" } ?? "append refused")
        }
        if let last = lastPts { lastStep = pts - last }
        lastPts = pts
        frames += 1
        waitForKey = false
        return .written
    }

    /// Closes the file. `done` runs on a queue of AVFoundation's, with the clip or why there is none
    /// (the file is removed then).
    public func finish(_ done: @escaping (Result<URL, Failure>) -> Void) {
        guard !finished else { return }
        finished = true
        guard let writer, let input, frames > 0, let last = lastPts else {
            self.writer?.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            done(.failure(.empty))
            return
        }
        // The last frame lasts as long as the one before it (or a 30 fps frame).
        let step = lastStep.flatMap { $0 > .zero ? $0 : nil } ?? CMTime(value: 1, timescale: 30)
        input.markAsFinished()
        writer.endSession(atSourceTime: last + step)
        let url = self.url
        writer.finishWriting {
            if writer.status == .completed {
                done(.success(url))
            } else {
                try? FileManager.default.removeItem(at: url)
                done(.failure(.writer(writer.error.map { "\($0)" } ?? "status \(writer.status.rawValue)")))
            }
        }
    }

    private func open(format: CMVideoFormatDescription, at pts: CMTime) throws {
        try? FileManager.default.removeItem(at: url)
        let w: AVAssetWriter
        do { w = try AVAssetWriter(outputURL: url, fileType: .mp4) } catch { throw Failure.writer("\(error)") }
        w.shouldOptimizeForNetworkUse = true
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        i.expectsMediaDataInRealTime = true
        guard w.canAdd(i) else { throw Failure.writer("the H.264 track was refused") }
        w.add(i)
        guard w.startWriting() else { throw Failure.writer(w.error.map { "\($0)" } ?? "could not start") }
        w.startSession(atSourceTime: pts)
        writer = w
        input = i
        firstPts = pts
        dimensions = CMVideoFormatDescriptionGetDimensions(format)
    }
}
