// The control link over Wi-Fi, as bytes: the web app in the web view speaks the protocol itself
// (host/core/src/link.ts), this only carries what it sends and receives.
//
// DRAFT: no released tinkerglass serves this port yet, and the bytes are not protected. The goggles
// must not offer it before both ends authenticate and encrypt (README, "v2 draft").
import Foundation
import Network
import TinkerglassCore

/// Its state is only touched on its queue.
public final class ControlPipe: @unchecked Sendable {
    /// Proposed, next to Screen Cast's 47800/47801 and Network's setup port 47804.
    public static let defaultPort: UInt16 = 47805

    public struct Failure: LocalizedError {
        let text: String
        public var errorDescription: String? { text }
    }

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "tinkerglass.control")
    private var opened: ((Result<Void, Error>) -> Void)?
    private var closed = false

    public init(host: String, port: UInt16 = ControlPipe.defaultPort) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        connection = NWConnection(host: .init(host), port: .init(rawValue: port)!, using: NWParameters(tls: nil, tcp: tcp))
    }

    public func open() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                opened = { c.resume(with: $0) }
                connection.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready: self?.settle(.success(()))
                    // "waiting" is a refusal or no route: a goggles that comes later is a new connect
                    case .waiting(let e), .failed(let e): self?.settle(.failure(Failure(text: e.localizedDescription))); self?.end()
                    case .cancelled: self?.settle(.failure(Failure(text: "closed")))
                    default: break
                    }
                }
                connection.start(queue: queue)
            }
        }
    }

    private func settle(_ r: Result<Void, Error>) { opened?(r); opened = nil }
    private func end() { if !closed { closed = true; connection.cancel() } }

    public func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { e in
                if let e { c.resume(throwing: Failure(text: e.localizedDescription)) } else { c.resume() }
            })
        }
    }

    /// The next bytes; throws once the goggles closed the connection.
    public func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, _, e in
                if let data, !data.isEmpty { c.resume(returning: data) }
                else { c.resume(throwing: Failure(text: e?.localizedDescription ?? "the goggles closed the connection")) }
            }
        }
    }

    public func close() { queue.async { self.end() } }
}
