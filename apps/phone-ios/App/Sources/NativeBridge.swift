// What the site asks of the app (host/web/src/lib/native.ts): find the goggles, carry the control
// link's bytes, show the picture, set up Wi-Fi. Only the site itself may ask: the mods' own panels
// run in sandboxed frames of the same web view and get nothing here.
import TinkerglassCore
import TinkerglassNet
import TinkerglassViewer
import WebKit

@MainActor
final class NativeBridge: NSObject, ObservableObject, WKScriptMessageHandlerWithReply {
    enum Sheet: String, Identifiable { case watch, wifi; var id: String { rawValue } }

    @Published var watching = false { didSet { if !watching { finish(&watchDone) } } }
    @Published var settingUp = false { didSet { if !settingUp { finish(&setupDone) } } }

    private let model: ViewerModel
    private let defaults = UserDefaults.standard
    private var pipes: [Int: ControlPipe] = [:]
    private var nextPipe = 1
    private var opening: ControlPipe?
    private var discoverer: Discoverer?
    private var watchDone: CheckedContinuation<Void, Never>?
    private var setupDone: CheckedContinuation<Void, Never>?
    private var findAfterSetup = false

    init(model: ViewerModel) { self.model = model }

    struct Refusal: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        let from = message.frameInfo
        guard from.isMainFrame, from.securityOrigin.protocol == WebSite.scheme,
              let body = message.body as? [String: Any], let op = body["op"] as? String else { return (nil, "not allowed") }
        do { return (try await answer(op, body), nil) } catch { return (nil, error.localizedDescription) }
    }

    private func answer(_ op: String, _ q: [String: Any]) async throws -> [String: Any] {
        switch op {
        case "host":
            return ["host": defaults.string(forKey: "control.host") ?? Discovery.hotspotAddress]
        case "find":
            return ["host": try await find(q["host"] == nil ? nil : try Self.host(q))]
        case "open":
            let host = try Self.host(q)
            let port = UInt16(clamping: defaults.integer(forKey: "controlPort"))   // a launch argument, for tests
            let pipe = ControlPipe(host: host, port: port > 0 ? port : ControlPipe.defaultPort)
            opening = pipe
            defer { if opening === pipe { opening = nil } }
            try await pipe.open()
            defaults.set(host, forKey: "control.host")
            let id = nextPipe
            nextPipe += 1
            pipes[id] = pipe
            return ["id": id]
        case "send":
            guard let s = q["data"] as? String, let d = Data(base64Encoded: s) else { throw Refusal("no data") }
            try await pipe(q).send(d)
            return [:]
        case "recv":
            return ["data": try await pipe(q).receive().base64EncodedString()]
        case "close":
            if let id = q["id"] as? Int { pipes.removeValue(forKey: id)?.close() }
            return [:]
        case "cancel":
            reset()
            return [:]
        case "watch":
            guard !watching else { throw Refusal("the picture is already open") }
            model.address = try Self.host(q)
            defaults.set(model.address, forKey: "control.host")
            model.connect()
            await withCheckedContinuation { watchDone = $0; watching = true }
            return [:]
        case "wifiSetup":
            findAfterSetup = false
            await withCheckedContinuation { setupDone = $0; settingUp = true }
            return ["host": findAfterSetup ? try await find() : ""]
        default:
            throw Refusal("unknown request \(op)")
        }
    }

    func setupFinished(find: Bool) {
        if find { findAfterSetup = true }
        settingUp = false
    }

    /// Ends the search and the pipes: the page cancelled, or loaded again and has forgotten them.
    func reset() {
        discoverer?.cancel()
        opening?.close()
        pipes.values.forEach { $0.close() }
        pipes = [:]
    }

    private func finish(_ c: inout CheckedContinuation<Void, Never>?) { c?.resume(); c = nil }

    private func pipe(_ q: [String: Any]) throws -> ControlPipe {
        guard let id = q["id"] as? Int, let p = pipes[id] else { throw Refusal("the connection is closed") }
        return p
    }

    private static func host(_ q: [String: Any]) throws -> String {
        guard let s = q["host"] as? String, Discovery.ipv4(s) != nil else { throw Refusal("Enter the goggles' address as four numbers, like 192.168.4.1.") }
        return s
    }

    private func find(_ host: String? = nil) async throws -> String {
        discoverer?.cancel()
        let d = Discoverer(queue: DispatchQueue(label: "tinkerglass.find"))
        discoverer = d
        let extra = [host, defaults.string(forKey: "control.host"), defaults.string(forKey: "findHost")].compactMap { $0 }
        return try await withCheckedThrowingContinuation { c in
            d.start(extraHosts: extra) { e, why in
                if let e { c.resume(returning: e.host) } else { c.resume(throwing: Refusal(why ?? "no goggles answered")) }
            }
        }
    }
}
