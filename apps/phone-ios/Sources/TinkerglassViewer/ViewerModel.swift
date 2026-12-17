// The app's state: which goggles, the session with them, retries, and the numbers the stats panel
// shows. Network events arrive on a private queue; everything @Published changes on the main queue.
import Combine
import CoreMedia
import Foundation
import TinkerglassCore
import TinkerglassNet
import TinkerglassVideo

public final class ViewerModel: ObservableObject {
    public enum Phase: Equatable {
        case idle
        case finding
        case connecting(String)
        case live
        case retrying(reason: String, seconds: Int)
        case ended(String)

        public var hasSession: Bool {
            switch self {
            case .connecting, .live, .retrying: return true
            default: return false
            }
        }
    }

    public struct Stats: Equatable {
        public var size = "–"
        public var fps = 0.0
        public var mbit = 0.0
        public var latencyP50: Double?
        public var latencyP95: Double?
        public var rttMs: Double?
        public var shownDropped = 0
        public var rendererErrors = 0
        public var bridgeDropped: UInt32 = 0
        public var bridgeLagMs: Double?
        public var bridgeFps: UInt32 = 0
        public var keyFrames = 0
        public var reconnects = 0
        public var endpoint = ""
    }

    /// Recording the stream to a clip (ClipRecorder), saved by `clipSaver` when it stops.
    public enum Recording: Equatable {
        case off
        /// Asked to record: getting permission, then waiting for a key frame to start the clip on.
        case waiting
        case on(since: Date)
        /// Stopped; the clip is being finished and saved.
        case saving
    }

    /// A short message for the user about a recording (saved, or why not). `id` tells two equal texts apart.
    public struct Note: Equatable {
        public let id = UUID()
        public let text: String
    }

    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var recording: Recording = .off
    @Published public private(set) var note: Note?
    @Published public private(set) var stats = Stats()
    @Published public var address: String { didSet { defaults.set(address, forKey: Keys.address) } }
    @Published public private(set) var recent: [String]

    public let renderer = DisplayRenderer()
    private let defaults: UserDefaults
    private let net = DispatchQueue(label: "tinkerglass.net", qos: .userInitiated)
    private var client: ScreenCastClient?
    private var discoverer: Discoverer?
    private var endpoint: Discovery.Endpoint?
    private var policy = ReconnectPolicy()
    private var retry: DispatchWorkItem?
    private var statsTimer: Timer?
    private var resumeOnActive = false
    /// Counts sessions, so an event of an earlier one (already replaced) changes nothing.
    private var session = 0
    private let measure = Measurements()
    /// Keeps finished clips. The iOS app saves to Photos; by default they go to the Documents folder.
    public var clipSaver: ClipSaver = FolderClipSaver.documents(place: "the app's Documents folder")
    /// The clip being written. Only touched on the net queue.
    private var recorder: ClipRecorder?
    /// Addresses always asked during discovery besides the hotspot (the macOS harness adds 127.0.0.1).
    public var extraDiscoveryHosts: [String] = []

    private enum Keys {
        static let address = "tinkerglass.address"
        static let recent = "tinkerglass.recent"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        address = defaults.string(forKey: Keys.address) ?? Discovery.hotspotAddress
        recent = defaults.stringArray(forKey: Keys.recent) ?? []
        renderer.onEnqueue = { [measure] au in measure.shown(au) }
        renderer.onSize = { [weak self] d in
            DispatchQueue.main.async { self?.stats.size = "\(d.width)×\(d.height)" }
        }
    }

    // MARK: user actions (main queue)

    /// `host` or `host:port`; the port defaults to Screen Cast's 47800.
    public static func parse(_ text: String) -> Discovery.Endpoint? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let parts = t.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2 {
            guard let port = UInt16(parts[1]), port > 0, !parts[0].isEmpty else { return nil }
            return .init(host: String(parts[0]), port: port)
        }
        guard parts.count == 1, !t.contains(" ") else { return nil }
        return .init(host: t, port: Discovery.defaultStreamPort)
    }

    public func connect() {
        guard let e = Self.parse(address) else { phase = .ended("“\(address)” is not an address: use 192.168.4.1 or host:port."); return }
        policy.reset()
        stats = Stats()
        measure.reset()
        renderer.reset()
        start(e)
    }

    public func find() {
        cancelRetry()
        discoverer?.cancel()
        phase = .finding
        let d = Discoverer(queue: net)
        discoverer = d
        d.start(extraHosts: extraDiscoveryHosts) { [weak self] e, why in
            DispatchQueue.main.async {
                guard let self, self.discoverer === d else { return }
                self.discoverer = nil
                if let e {
                    self.address = e.port == Discovery.defaultStreamPort ? e.host : e.description
                    self.connect()
                } else {
                    self.phase = .ended(why ?? "no goggles answered")
                }
            }
        }
    }

    public func disconnect() {
        stopRecording()
        session += 1
        cancelRetry()
        discoverer?.cancel()
        discoverer = nil
        resumeOnActive = false
        client?.stop()
        client = nil
        stopStatsTimer()
        renderer.reset()
        phase = .idle
    }

    /// The app left the screen (and no picture-in-picture keeps it): leave, so the goggles' one
    /// viewer slot is free; come back when the app does.
    public func didEnterBackground() {
        guard phase.hasSession else { return }
        let e = endpoint
        disconnect()
        resumeOnActive = e != nil
        endpoint = e
    }

    public func didBecomeActive() {
        guard resumeOnActive, let e = endpoint else { return }
        resumeOnActive = false
        policy.reset()
        start(e)
    }

    // MARK: session

    private func start(_ e: Discovery.Endpoint) {
        cancelRetry()
        client?.stop()
        endpoint = e
        stats.endpoint = e.description
        phase = .connecting(e.description)
        remember(e)
        session += 1
        let id = session
        let c = ScreenCastClient(endpoint: e, queue: net) { [weak self] event in self?.handle(event, session: id) }
        client = c
        c.start()
        startStatsTimer()
    }

    /// On the net queue.
    private func handle(_ event: ScreenCastClient.Event, session id: Int) {
        switch event {
        case .connected:
            break
        case .info:
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session == id, self.phase.hasSession else { return }
                self.phase = .live
            }
        case .frame(let au):
            measure.arrived(au)
            renderer.submit(au)
            if recorder != nil { record(au) }
        case .pong(let pc, let device, let at):
            measure.pong(pc: pc, device: device, at: at)
        case .stat(let s):
            measure.bridge(s)
        case .ended(let reason, let delivered):
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session == id else { return }
                self.ended(reason, delivered: delivered)
            }
        }
    }

    private func ended(_ reason: String, delivered: Bool) {
        guard reason != "stopped" else { return }
        // the clip ends with the session; a reconnect does not continue it
        stopRecording()
        client = nil
        if delivered { policy.sessionDeliveredVideo() }
        guard !Problem.isFinal(reason), let e = endpoint, let delay = policy.nextDelay() else {
            stopStatsTimer()
            phase = .ended(Problem.explain(reason))
            return
        }
        stats.reconnects += 1
        phase = .retrying(reason: Problem.explain(reason), seconds: Int(delay))
        let w = DispatchWorkItem { [weak self] in self?.start(e) }
        retry = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    private func cancelRetry() { retry?.cancel(); retry = nil }

    // MARK: recording

    /// Starts a clip at the next key frame, or stops and saves the one being recorded.
    public func toggleRecording() {
        switch recording {
        case .off: startRecording()
        case .waiting, .on: stopRecording()
        case .saving: break
        }
    }

    public func startRecording() {
        guard phase == .live, recording == .off else { return }
        recording = .waiting
        clipSaver.prepare { [weak self] in
            guard let self, self.recording == .waiting, self.phase == .live else { return }
            let url = RecordingClock.newClipURL()
            self.net.async { self.recorder = ClipRecorder(url: url) }
        }
    }

    /// Stops recording; the clip is finished and saved. Nothing happens when not recording.
    public func stopRecording() {
        guard recording == .waiting || recording.isOn else { return }
        recording = .saving
        net.async { [weak self] in
            guard let self else { return }
            if self.recorder == nil {
                // stopped before the recorder was made
                DispatchQueue.main.async { if self.recording == .saving { self.recording = .off } }
            } else {
                self.finishClip(continuing: false)
            }
        }
    }

    /// On the net queue.
    private func record(_ au: AccessUnit) {
        guard let r = recorder else { return }
        do {
            switch try r.append(au) {
            case .written:
                if r.frames == 1 {
                    DispatchQueue.main.async { [weak self] in
                        if self?.recording == .waiting { self?.recording = .on(since: Date()) }
                    }
                }
            case .waiting:
                break
            case .formatChanged:
                // a new size or encoder: save what we have and go on in a new clip from this key frame
                finishClip(continuing: true, note: "The picture changed size: saved the clip so far and kept recording.")
                let next = ClipRecorder(url: RecordingClock.newClipURL())
                recorder = next
                _ = try next.append(au)
            }
        } catch {
            // first the state (main queue, in order with the clip's own completion), then the clip
            DispatchQueue.main.async { [weak self] in
                if self?.recording != .off { self?.recording = .saving }
            }
            finishClip(continuing: false, note: "Recording stopped: \(error)")
        }
    }

    /// On the net queue: closes the current clip and hands it to the saver. `continuing` keeps the
    /// recording state (another clip follows); `note` replaces the saver's message.
    private func finishClip(continuing: Bool, note: String? = nil) {
        guard let r = recorder else { return }
        recorder = nil
        let seconds = r.seconds
        r.finish { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                let settle = { (text: String) in
                    self.note = Note(text: text)
                    if !continuing && self.recording == .saving { self.recording = .off }
                }
                switch result {
                case .success(let url):
                    self.clipSaver.save(url, seconds: seconds) { saved in settle(note.map { "\($0) \(saved)." } ?? saved) }
                case .failure(let why):
                    settle(note ?? "Not saved: \(why)")
                }
            }
        }
    }

    private func remember(_ e: Discovery.Endpoint) {
        let text = e.port == Discovery.defaultStreamPort ? e.host : e.description
        recent = Array(([text] + recent.filter { $0 != text }).prefix(6))
        defaults.set(recent, forKey: Keys.recent)
    }

    private func startStatsTimer() {
        guard statsTimer == nil else { return }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.refreshStats() }
        RunLoop.main.add(t, forMode: .common)
        statsTimer = t
    }

    private func stopStatsTimer() { statsTimer?.invalidate(); statsTimer = nil }

    private func refreshStats() {
        let m = measure.snapshot()
        renderer.snapshot { [weak self] c in
            DispatchQueue.main.async {
                guard let self else { return }
                var s = self.stats
                s.fps = m.fps; s.mbit = m.mbit
                s.latencyP50 = m.p50; s.latencyP95 = m.p95; s.rttMs = m.rttMs
                s.bridgeDropped = m.bridgeDropped; s.bridgeLagMs = m.bridgeLagMs; s.bridgeFps = m.bridgeFps
                s.keyFrames = m.keys
                s.shownDropped = c.dropped; s.rendererErrors = c.errors
                if s != self.stats { self.stats = s }
            }
        }
    }
}

/// Numbers from two queues (network and render), behind a lock.
final class Measurements {
    struct Snapshot {
        var fps = 0.0, mbit = 0.0
        var p50: Double?, p95: Double?, rttMs: Double?
        var bridgeDropped: UInt32 = 0, bridgeLagMs: Double?, bridgeFps: UInt32 = 0
        var keys = 0
    }

    private let lock = NSLock()
    private var clock = ClockSync()
    private var latency = LatencyStats(capacity: 300)
    private var meter = RateMeter()
    private var keys = 0
    private var lastStat: BridgeStat?

    func reset() {
        lock.lock(); defer { lock.unlock() }
        clock = ClockSync(); latency.reset(); meter = RateMeter(); keys = 0; lastStat = nil
    }

    func arrived(_ au: AccessUnit) {
        lock.lock(); defer { lock.unlock() }
        meter.add(bytes: au.data.count, at: au.receivedMicros)
        if au.isKey { keys += 1 }
    }

    /// Bridge stamp → handed to the display layer (its hardware decode adds a few ms).
    func shown(_ au: AccessUnit) {
        let now = MonotonicClock.nowMicros()
        lock.lock(); defer { lock.unlock() }
        if let age = clock.ageMicros(ofDeviceStamp: au.ptsMicros, at: now), age >= 0, age < 10_000_000 {
            latency.add(Double(age) / 1000)
        }
    }

    func pong(pc: UInt64, device: UInt64, at: UInt64) {
        lock.lock(); defer { lock.unlock() }
        clock.add(pcMicros: pc, deviceMicros: device, nowMicros: at)
    }

    func bridge(_ s: BridgeStat) {
        lock.lock(); defer { lock.unlock() }
        lastStat = s
    }

    func snapshot() -> Snapshot {
        let now = MonotonicClock.nowMicros()
        lock.lock(); defer { lock.unlock() }
        let r = meter.rates(at: now)
        var s = Snapshot(fps: r.perSecond, mbit: r.mbit, p50: latency.percentile(0.5), p95: latency.percentile(0.95),
                         rttMs: clock.bestRttMicros.map { Double($0) / 1000 }, keys: keys)
        if let b = lastStat {
            s.bridgeDropped = b.dropped
            s.bridgeLagMs = Double(b.lagMicros) / 1000
            s.bridgeFps = b.intervalMs > 0 ? UInt32((Double(b.sent) * 1000 / Double(b.intervalMs)).rounded()) : b.sent
        }
        return s
    }
}

extension ViewerModel.Recording {
    public var isOn: Bool { if case .on = self { return true } else { return false } }
}
