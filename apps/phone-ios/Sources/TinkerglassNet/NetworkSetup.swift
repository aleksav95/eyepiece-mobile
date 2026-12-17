// Tells the goggles which Wi-Fi network to join, over their hotspot (SetupExchange has the protocol).
import Foundation
import Network
import TinkerglassCore

public final class NetworkSetup: Sendable {
    public static let defaultPort: UInt16 = 47804
    static let connectTimeout: TimeInterval = 4
    static let exchangeTimeout: TimeInterval = 9        // the goggles give one phone 10 s

    public enum Failure: Error, Equatable {
        /// Nothing answers: not on the goggles' Wi-Fi, or the switch is off.
        case unreachable(String)
        case wrongCode
        /// The goggles do not take this name or password.
        case refused(String)
        case broken(String)
    }

    public let endpoint: Discovery.Endpoint
    private let queue = DispatchQueue(label: "tinkerglass.setup")

    public init(endpoint: Discovery.Endpoint = .init(host: Discovery.hotspotAddress, port: NetworkSetup.defaultPort)) {
        self.endpoint = endpoint
    }

    /// Returns once the goggles have the network and are about to leave the hotspot for it.
    public func send(name: String, password: String, code: String) async throws {
        let line = LineConnection(endpoint: endpoint, queue: queue)
        defer { line.close() }
        let hello = try await greeting(line)
        line.deadline(after: Self.exchangeTimeout)
        do {
            var x = try SetupExchange(greeting: hello, code: code)
            try await line.send(x.firstLine)
            try x.check(reply: try await line.next())
            try await line.send(try x.networkLine(name: name, password: password))
            if let why = try x.refusal(in: try await line.next()) { throw Failure.refused(why) }
        } catch SetupExchange.Failure.wrongCode {
            throw Failure.wrongCode
        } catch let f as Failure {
            throw f
        } catch is SetupExchange.Failure {
            throw Failure.broken("what answered at \(endpoint) does not speak this app's version of the setup")
        } catch {
            throw Failure.broken("the connection to the goggles broke off")
        }
    }

    /// How the goggles' last join failed ("join", "busy", "other"), nil when none did. Throws
    /// `unreachable` while the goggles are away trying, or have joined.
    public func lastFailure() async throws -> String? {
        let line = LineConnection(endpoint: endpoint, queue: queue)
        defer { line.close() }
        guard let g = SetupExchange.greeting(try await greeting(line)) else { throw Failure.broken("not the goggles") }
        return g.last
    }

    private func greeting(_ line: LineConnection) async throws -> String {
        line.deadline(after: Self.connectTimeout)
        do {
            try await line.open()
            return try await line.next()
        } catch let e as NWError {
            throw Failure.unreachable(ScreenCastClient.describe(e))
        } catch {
            throw Failure.unreachable("no answer (timed out)")
        }
    }
}

/// A TCP connection read line by line. Its state is only touched on `queue` (hence Sendable); closing
/// it fails what waits.
private final class LineConnection: @unchecked Sendable {
    struct Closed: Error {}
    private static let maxLine = 1024

    private let queue: DispatchQueue
    private let connection: NWConnection
    private var buffer = Data()
    private var opening: CheckedContinuation<Void, Error>?
    private var reading: CheckedContinuation<String, Error>?
    private var timer: DispatchWorkItem?
    private var over = false

    init(endpoint: Discovery.Endpoint, queue: DispatchQueue) {
        self.queue = queue
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        params.prohibitedInterfaceTypes = [.cellular]   // the hotspot has no internet: never over mobile data
        connection = NWConnection(host: .init(endpoint.host), port: .init(rawValue: endpoint.port) ?? .any, using: params)
    }

    func deadline(after s: TimeInterval) {
        queue.async { [self] in
            timer?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.fail(Closed()) }
            timer = w
            queue.asyncAfter(deadline: .now() + s, execute: w)
        }
    }

    func open() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard !over else { return c.resume(throwing: Closed()) }
                opening = c
                connection.stateUpdateHandler = { [weak self] s in
                    guard let self else { return }
                    switch s {
                    case .ready:
                        self.opening?.resume()
                        self.opening = nil
                        self.receive()
                    case .waiting(let e), .failed(let e): self.fail(e)
                    default: break
                    }
                }
                connection.start(queue: queue)
            }
        }
    }

    func send(_ s: String) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(s.utf8), completion: .contentProcessed { e in
                if let e { c.resume(throwing: e) } else { c.resume() }
            })
        }
    }

    func next() async throws -> String {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
            queue.async { [self] in
                reading = c
                deliver()
                if over, let r = reading {
                    reading = nil
                    r.resume(throwing: Closed())
                }
            }
        }
    }

    func close() { queue.async { [self] in fail(Closed()) } }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maxLine) { [weak self] d, _, complete, e in
            guard let self, !self.over else { return }
            if let d { self.buffer.append(d) }
            self.deliver()
            if complete || e != nil || self.buffer.count > Self.maxLine { return self.fail(e ?? Closed()) }
            self.receive()
        }
    }

    private func deliver() {
        guard let c = reading, let i = buffer.firstIndex(of: 10) else { return }
        let line = String(decoding: buffer[buffer.startIndex..<i], as: UTF8.self)
        buffer = Data(buffer[(i + 1)...])
        reading = nil
        c.resume(returning: line)
    }

    private func fail(_ e: Error) {
        guard !over else { return }
        over = true
        timer?.cancel()
        connection.stateUpdateHandler = nil
        connection.cancel()
        opening?.resume(throwing: e)
        opening = nil
        reading?.resume(throwing: e)
        reading = nil
    }
}
