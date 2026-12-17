// One viewing session with Screen Cast over TCP (mods/screencast/README.md, "Over the network"):
// connect to the bridge's listener (47800), send PING and HELO for the H.264 liveview, read INFO,
// then FRAM records until either side ends it; PING once a second for the clock offset. A session
// is one connection: the owner decides whether to try again (ReconnectPolicy).
import Foundation
import Network
import TinkerglassCore

public final class ScreenCastClient {
    public enum Event {
        case connected
        case info(StreamInfo)
        case frame(AccessUnit)
        case stat(BridgeStat)
        case pong(pcMicros: UInt64, deviceMicros: UInt64, receivedMicros: UInt64)
        /// The session is over. `deliveredVideo`: at least one frame came in.
        case ended(reason: String, deliveredVideo: Bool)
    }

    public static let connectTimeout: TimeInterval = 6
    /// No byte for this long after INFO: the link is lost (the bridge sends STAT every second).
    public static let silenceTimeout: TimeInterval = 3
    public static let pingInterval: TimeInterval = 1

    public let endpoint: Discovery.Endpoint
    public let nonce = Wire.newNonce()
    private let queue: DispatchQueue
    private var connection: NWConnection?
    private let reader: RecordReader
    private var timer: DispatchSourceTimer?
    private var startedAt: UInt64 = 0
    private var lastByteAt: UInt64 = 0
    private var lastPingAt: UInt64 = 0
    private var ready = false
    private var gotInfo = false
    private var frames = 0
    private var over = false
    private let onEvent: (Event) -> Void

    /// `onEvent` runs on `queue`.
    public init(endpoint: Discovery.Endpoint, queue: DispatchQueue, onEvent: @escaping (Event) -> Void) {
        self.endpoint = endpoint
        self.queue = queue
        self.onEvent = onEvent
        self.reader = RecordReader(nonce: nonce)
    }

    public func start() {
        queue.async { [self] in
            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 5
            tcp.connectionTimeout = Int(Self.connectTimeout)
            let params = NWParameters(tls: nil, tcp: tcp)
            // The goggles' hotspot has no internet: never let iOS send this over mobile data instead.
            params.prohibitedInterfaceTypes = [.cellular]
            params.serviceClass = .interactiveVideo
            guard let port = NWEndpoint.Port(rawValue: endpoint.port) else { return finish("bad port \(endpoint.port)") }
            let c = NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: params)
            connection = c
            c.stateUpdateHandler = { [weak self] state in self?.state(state) }
            startedAt = MonotonicClock.nowMicros()
            c.start(queue: queue)
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.25, repeating: 0.25)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    /// Leaves: a QUIT when the bridge is streaming to us, then the connection closes.
    public func stop() {
        queue.async { [self] in
            guard !over else { return }
            guard gotInfo, let c = connection else { return finish("stopped") }
            // cancel() drops unsent bytes: close only once QUIT is out (or after half a second)
            over = true
            timer?.cancel()
            timer = nil
            var closed = false
            let close = { [self] in
                guard !closed else { return }
                closed = true
                c.stateUpdateHandler = nil
                c.cancel()
                connection = nil
                onEvent(.ended(reason: "stopped", deliveredVideo: frames > 0))
            }
            c.send(content: Data(Wire.quit()), completion: .contentProcessed { _ in self.queue.async(execute: close) })
            queue.asyncAfter(deadline: .now() + 0.5, execute: close)
        }
    }

    private func state(_ s: NWConnection.State) {
        switch s {
        case .ready:
            guard !ready else { return }
            ready = true
            lastByteAt = MonotonicClock.nowMicros()
            onEvent(.connected)
            sendPing()
            send(Wire.hello(nonce: nonce, pixelFormat: .h264))
            receive()
        case .waiting(let e):
            // NWConnection would keep retrying by itself; a session gives up and says why
            finish(Self.describe(e))
        case .failed(let e):
            finish(Self.describe(e))
        default:
            break
        }
    }

    private func tick() {
        let now = MonotonicClock.nowMicros()
        if !ready, now - startedAt > UInt64(Self.connectTimeout * 1_000_000) {
            return finish("no answer from \(endpoint) (timed out)")
        }
        if ready, now - lastByteAt > UInt64((gotInfo ? Self.silenceTimeout : Self.connectTimeout) * 1_000_000) {
            return finish(gotInfo ? "the stream stopped (no data for \(Int(Self.silenceTimeout)) s)"
                                  : "the goggles accepted the connection but sent no video (timed out)")
        }
        if ready, now - lastPingAt >= UInt64(Self.pingInterval * 1_000_000) { sendPing() }
    }

    private func sendPing() {
        lastPingAt = MonotonicClock.nowMicros()
        send(Wire.ping(pcMicros: lastPingAt))
    }

    private func send(_ bytes: [UInt8]) {
        connection?.send(content: Data(bytes), completion: .contentProcessed { [weak self] error in
            if let error { self?.finish(Self.describe(error)) }
        })
    }

    private func receive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { [weak self] data, _, complete, error in
            guard let self, !self.over else { return }
            if let data, !data.isEmpty {
                self.lastByteAt = MonotonicClock.nowMicros()
                do {
                    for record in try self.reader.push(data) {
                        self.handle(record)
                        if self.over { return }
                    }
                } catch {
                    return self.finish("\(error)")
                }
            }
            if let error { return self.finish(Self.describe(error)) }
            if complete { return self.finish(self.gotInfo ? "the goggles ended the stream" : "the goggles closed the connection") }
            self.receive()
        }
    }

    private func handle(_ r: Incoming) {
        switch r {
        case .info(let info):
            guard info.pixelFormat == Wire.PixelFormat.h264.rawValue else {
                return finish("the goggles sent NV12 frames, not the H.264 liveview")
            }
            gotInfo = true
            onEvent(.info(info))
        case .frame(let pts, let seq, let data):
            frames += 1
            onEvent(.frame(AccessUnit(data: data, ptsMicros: pts, seq: seq, isKey: H264.isKeyFrame(data),
                                      receivedMicros: MonotonicClock.nowMicros())))
        case .pong(let pc, let device):
            onEvent(.pong(pcMicros: pc, deviceMicros: device, receivedMicros: MonotonicClock.nowMicros()))
        case .stat(let s):
            onEvent(.stat(s))
        case .done(let reason):
            finish(reason)
        }
    }

    private func finish(_ reason: String) {
        guard !over else { return }
        over = true
        timer?.cancel()
        timer = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        onEvent(.ended(reason: reason, deliveredVideo: frames > 0))
    }

    static func describe(_ e: NWError) -> String {
        switch e {
        case .posix(let code):
            switch code {
            case .ECONNREFUSED: return "connection refused"
            case .ETIMEDOUT: return "no answer (timed out)"
            case .EHOSTUNREACH, .ENETUNREACH: return "the goggles are unreachable from this network (no route)"
            case .ECONNRESET: return "the connection was reset"
            default: return "\(code)"
            }
        case .dns(let code): return "address lookup failed (\(code))"
        default:
            let s = "\(e)"
            return s.contains("PolicyDenied") || s.contains("-65570") ? "local network access was denied" : s
        }
    }
}
