// Shows the liveview with the lowest delay iOS offers: an AVSampleBufferDisplayLayer decodes in
// hardware and, with each sample marked "display immediately", shows a frame as soon as it is
// decoded (no timebase, no buffering for smoothness). Units wait in a small AuQueue while the
// renderer is busy; when it falls behind, the queue drops to the next key frame. A failed renderer
// (iOS resets the decoder when the app goes to the background, for one) is flushed and resumes at
// the next key frame, which the liveview sends at least every 30 frames.
import AVFoundation
import CoreMedia
import Foundation
import TinkerglassCore

public final class DisplayRenderer {
    public struct Counters: Equatable, Sendable {
        public var enqueued = 0
        public var dropped = 0
        public var flushes = 0
        public var errors = 0
        public var lastError: String?
    }

    public let layer: AVSampleBufferDisplayLayer
    private let factory = SampleBufferFactory()
    private var queue = AuQueue(capacity: 4)
    private let work = DispatchQueue(label: "tinkerglass.render", qos: .userInteractive)
    private var waitingForRenderer = false
    private var counters = Counters()
    private var size: CMVideoDimensions?

    /// Called on the render queue for each unit handed to the renderer (its latency to screen is
    /// this moment plus the hardware decode, a few ms).
    public var onEnqueue: ((AccessUnit) -> Void)?
    /// Called on the render queue when the picture size changes.
    public var onSize: ((CMVideoDimensions) -> Void)?

    public init(layer: AVSampleBufferDisplayLayer = AVSampleBufferDisplayLayer()) {
        self.layer = layer
        layer.videoGravity = .resizeAspect
    }

    private var renderer: AVSampleBufferVideoRenderer { layer.sampleBufferRenderer }

    /// Hands over a unit from the network (any thread).
    public func submit(_ au: AccessUnit) {
        work.async { [self] in
            if !queue.push(au) { counters.dropped = queue.dropped }
            drain()
        }
    }

    /// Clears the picture and everything queued (a new session).
    public func reset(removingImage: Bool = true) {
        work.async { [self] in
            renderer.stopRequestingMediaData()
            waitingForRenderer = false
            queue.resync()
            factory.reset()
            size = nil
            renderer.flush(removingDisplayedImage: removingImage, completionHandler: nil)
        }
    }

    /// The counters, read on the render queue.
    public func snapshot(_ done: @escaping (Counters) -> Void) {
        work.async { [self] in
            var c = counters
            c.dropped = queue.dropped
            done(c)
        }
    }

    private func drain() {
        let r = renderer
        if r.status == .failed || r.requiresFlushToResumeDecoding {
            counters.errors += 1
            counters.lastError = r.error.map { "\($0.localizedDescription)" } ?? counters.lastError
            counters.flushes += 1
            r.flush()
            factory.reset()
            queue.resync()
            return
        }
        while let au = queue.items.first {
            guard r.isReadyForMoreMediaData else {
                if !waitingForRenderer {
                    waitingForRenderer = true
                    r.requestMediaDataWhenReady(on: work) { [weak self] in
                        guard let self else { return }
                        self.renderer.stopRequestingMediaData()
                        self.waitingForRenderer = false
                        self.drain()
                    }
                }
                return
            }
            _ = queue.pop()
            do {
                guard let sample = try factory.sampleBuffer(au) else { continue }
                if factory.formatChanged {
                    if size != nil { r.flush(); counters.flushes += 1 }
                    if let d = factory.dimensions { size = d; onSize?(d) }
                }
                r.enqueue(sample)
                counters.enqueued += 1
                onEnqueue?(au)
            } catch {
                counters.errors += 1
                counters.lastError = "\(error)"
                factory.reset()
                queue.resync()
                return
            }
        }
    }
}
