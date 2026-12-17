// tgcast-check: the iPhone app's network and video code without a screen, on a Mac.
//
//   tgcast-check --host=192.168.4.1 [--port=47800] [--seconds=10]   watch, decode, report
//   tgcast-check --discover [--extra=127.0.0.1] [--seconds=10]       find the goggles first
//   tgcast-check --file=liveview.h264                                 decode a recorded stream
//   tgcast-check --model --host=ADDRESS [--seconds=20]                the app's ViewerModel: phases, retries
//                [--record=FOLDER]                                    …and record from the first live moment
//                                                                     until the end, saving into FOLDER
//
// It connects exactly as the app does (ScreenCastClient), builds sample buffers as the app does
// (SampleBufferFactory) and decodes them with VideoToolbox. Exit status 0 when video decoded.
import CoreMedia
import Foundation
import TinkerglassCore
import TinkerglassNet
import TinkerglassVideo
import TinkerglassViewer
import Combine

var args = [String: String]()
for a in CommandLine.arguments.dropFirst() {
    let p = a.drop(while: { $0 == "-" }).split(separator: "=", maxSplits: 1)
    args[String(p[0])] = p.count > 1 ? String(p[1]) : ""
}

func out(_ s: String) { FileHandle.standardOutput.write((s + "\n").data(using: .utf8)!) }
func fail(_ s: String) -> Never { FileHandle.standardError.write(("tgcast-check: " + s + "\n").data(using: .utf8)!); exit(1) }

if let path = args["file"] {
    guard let data = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
    let factory = SampleBufferFactory(), decoder = FrameDecoder()
    var keys = 0, waiting = 0, size = "", total: UInt64 = 0
    for (i, au) in H264.accessUnits(inStream: Array(data)).enumerated() {
        let unit = AccessUnit(data: au, ptsMicros: UInt64(i) * 16_667, seq: UInt32(i), isKey: H264.isKeyFrame(au), receivedMicros: 0)
        if unit.isKey { keys += 1 }
        do {
            guard let sample = try factory.sampleBuffer(unit, displayImmediately: false) else { waiting += 1; continue }
            if let o = try decoder.decode(sample) { size = "\(o.width)x\(o.height)"; total += o.decodeMicros }
        } catch { out("frame \(i): \(error)") }
    }
    out("decoded \(decoder.decoded) frames (\(size)), \(keys) key frames, \(waiting) before the first key frame, \(decoder.failed) failed, "
        + String(format: "%.2f ms per frame", decoder.decoded > 0 ? Double(total) / Double(decoder.decoded) / 1000 : 0))
    exit(decoder.decoded > 0 && decoder.failed == 0 ? 0 : 1)
}

let seconds = Double(args["seconds"] ?? "10") ?? 10
let queue = DispatchQueue(label: "tgcast-check")

func watch(_ endpoint: Discovery.Endpoint) {
    out("connecting to \(endpoint)…")
    let factory = SampleBufferFactory(), decoder = FrameDecoder()
    var clock = ClockSync(), latency = LatencyStats(capacity: 10_000), meter = RateMeter()
    var frames = 0, keys = 0, gaps = 0, lastSeq: UInt32?, info: StreamInfo?, lastStat: BridgeStat?
    var decodeTotal: UInt64 = 0
    var client: ScreenCastClient!
    client = ScreenCastClient(endpoint: endpoint, queue: queue) { event in
        switch event {
        case .connected: out("connected; HELO sent (nonce \(client.nonce))")
        case .info(let i): info = i; out("INFO: \(i.width)x\(i.height) \(i.fps) fps, pixfmt \(i.pixelFormat), protocol \(i.version)")
        case .frame(let au):
            frames += 1
            if au.isKey { keys += 1 }
            if let l = lastSeq, au.seq != l &+ 1 { gaps += 1 }
            lastSeq = au.seq
            meter.add(bytes: au.data.count, at: au.receivedMicros)
            do {
                if let s = try factory.sampleBuffer(au, displayImmediately: false), let o = try decoder.decode(s) {
                    decodeTotal += o.decodeMicros
                    let now = MonotonicClock.nowMicros()
                    if let age = clock.ageMicros(ofDeviceStamp: au.ptsMicros, at: now) { latency.add(Double(age) / 1000) }
                }
            } catch { out("frame \(au.seq): \(error)") }
        case .pong(let pc, let device, let at): clock.add(pcMicros: pc, deviceMicros: device, nowMicros: at)
        case .stat(let s):
            lastStat = s
            let r = meter.rates(at: MonotonicClock.nowMicros())
            out(String(format: "%5.1f fps %5.1f Mbit/s  decoded %d  latency p50 %@ p95 %@  rtt %@  bridge: sent %u dropped %u lag %.1f ms",
                       r.perSecond, r.mbit, decoder.decoded,
                       latency.percentile(0.5).map { String(format: "%.0f ms", $0) } ?? "–",
                       latency.percentile(0.95).map { String(format: "%.0f ms", $0) } ?? "–",
                       clock.bestRttMicros.map { String(format: "%.1f ms", Double($0) / 1000) } ?? "–",
                       s.sent, s.dropped, Double(s.lagMicros) / 1000))
        case .ended(let reason, let delivered):
            out("ended: \(reason) (\(Problem.explain(reason)))")
            report(delivered: delivered)
        }
    }
    func report(delivered: Bool) {
        out("summary: \(frames) frames received, \(keys) key frames, \(gaps) sequence gaps, \(decoder.decoded) decoded, \(decoder.failed) failed"
            + (info.map { ", stream \($0.width)x\($0.height)" } ?? "")
            + String(format: ", decode %.2f ms/frame", decoder.decoded > 0 ? Double(decodeTotal) / Double(decoder.decoded) / 1000 : 0)
            + ", latency p50 \(latency.percentile(0.5).map { String(format: "%.0f ms", $0) } ?? "–")"
            + " p95 \(latency.percentile(0.95).map { String(format: "%.0f ms", $0) } ?? "–")"
            + (lastStat.map { ", bridge lag \(Double($0.lagMicros) / 1000) ms" } ?? ""))
        exit(decoder.decoded > 0 && decoder.failed == 0 && gaps == 0 ? 0 : 1)
    }
    client.start()
    queue.asyncAfter(deadline: .now() + seconds) { client.stop() } // QUIT, then .ended reports
}

if args["model"] != nil, let host = args["host"] {
    // The app's own model (retries, explanations, stats), printing every phase change.
    let model = ViewerModel(defaults: UserDefaults(suiteName: "tinkerglass.check") ?? .standard)
    model.address = host
    let t0 = Date()
    var last: ViewerModel.Phase?
    let sub = model.$phase.sink { p in
        guard p != last else { return }
        last = p
        out(String(format: "%6.2f s  %@", Date().timeIntervalSince(t0), "\(p)"))
    }
    let statsSub = model.$stats.removeDuplicates { $0.reconnects == $1.reconnects && Int($0.fps) == Int($1.fps) }.sink { s in
        if s.fps > 0 { out(String(format: "         %@ %.0f fps %.1f Mbit/s latency p50 %@ reconnects %d", s.size, s.fps, s.mbit,
                                  s.latencyP50.map { String(format: "%.0f ms", $0) } ?? "–", s.reconnects)) }
    }
    var recordSubs = [AnyCancellable]()
    if let folder = args["record"] {
        model.clipSaver = FolderClipSaver(folder: URL(fileURLWithPath: folder))
        var asked = false
        recordSubs.append(model.$phase.sink { p in
            guard p == .live, !asked else { return }
            asked = true
            DispatchQueue.main.async { model.startRecording() }
        })
        recordSubs.append(model.$recording.removeDuplicates().sink { r in
            out(String(format: "%6.2f s  recording: %@", Date().timeIntervalSince(t0), "\(r)"))
        })
        recordSubs.append(model.$note.compactMap { $0 }.sink { n in
            out(String(format: "%6.2f s  note: %@", Date().timeIntervalSince(t0), n.text))
        })
    }
    model.connect()
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
        _ = (sub, statsSub, recordSubs)
        model.disconnect()
        out(String(format: "%6.2f s  disconnected by the check", Date().timeIntervalSince(t0)))
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { exit(0) }
    }
    RunLoop.main.run()
}

if args["discover"] != nil {
    let d = Discoverer(queue: queue)
    out("looking for goggles…")
    d.start(timeout: 20, extraHosts: (args["extra"] ?? "").split(separator: ",").map(String.init)) { e, why in
        guard let e else { fail(why ?? "nothing found") }
        out("found \(e) (\(d.sent) requests sent)")
        watch(e)
    }
} else if let host = args["host"] {
    watch(.init(host: host, port: UInt16(args["port"] ?? "") ?? Discovery.defaultStreamPort))
} else {
    fail("usage: tgcast-check --host=ADDRESS [--port=47800] [--seconds=10] | --discover [--extra=IP] | --file=stream.h264")
}
dispatchMain()
