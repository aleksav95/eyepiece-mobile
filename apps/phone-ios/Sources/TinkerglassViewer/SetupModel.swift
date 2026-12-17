// "Put the goggles on your Wi-Fi": sends a network's name and password to the goggles over their
// hotspot, then listens for the hotspot coming back, which means that the join failed.
import Foundation
import TinkerglassCore
import TinkerglassNet

@MainActor
final class SetupModel: ObservableObject {
    enum State: Equatable {
        case form(problem: String?)
        case sending
        /// The goggles have left the hotspot for this network.
        case joining(String)
    }

    @Published var shown = false { didSet { if !shown { leave() } } }
    @Published var name = ""
    @Published var password = ""
    @Published var code = "" { didSet { let d = Self.digits(code); if d != code { code = d } } }
    @Published private(set) var state = State.form(problem: nil)

    static let watchEvery: TimeInterval = 3

    private let goggles: NetworkSetup
    private var task: Task<Void, Never>?

    /// `setupAddress` (a launch argument, host:port) stands in for the goggles in tests.
    init(defaults: UserDefaults = .standard) {
        let test = defaults.string(forKey: "setupAddress").flatMap(ViewerModel.parse)
        goggles = test.map { NetworkSetup(endpoint: $0) } ?? NetworkSetup()
    }

    static func digits(_ s: String) -> String { String(s.filter { $0.isASCII && $0.isNumber }.prefix(6)) }

    /// What the goggles would refuse, said before anything is sent; nil when it can go.
    static func problem(name: String, password: String) -> String? {
        let bad: (Unicode.Scalar) -> Bool = { $0.value < 0x20 || $0.value == 0x7f || $0 == "\"" || $0 == "\\" }
        if name.isEmpty { return "Enter the network's name." }
        if name.utf8.count > SetupExchange.maxNameBytes { return "The name is too long: a Wi-Fi name has at most 32 bytes." }
        if name.unicodeScalars.contains(where: bad) { return "The goggles cannot use a name with quotes or backslashes." }
        if password.isEmpty { return nil }
        if !password.unicodeScalars.allSatisfy({ $0.isASCII && !bad($0) }) {
            return "The goggles can use only plain letters, digits and symbols in a password, without quotes or backslashes."
        }
        return SetupExchange.passwordBytes.contains(password.utf8.count) ? nil : "A Wi-Fi password has 8 to 63 characters. Leave it empty for an open network."
    }

    var canSend: Bool { !name.isEmpty && code.count == 6 && state != .sending }

    func open() {
        state = .form(problem: nil)
        shown = true
    }

    private func leave() {
        task?.cancel()
        task = nil
        password = ""
        code = ""
    }

    func again() {
        task?.cancel()
        state = .form(problem: nil)
    }

    func send() {
        // iOS adds a space after a suggested word; a network's name hardly ends in one
        let name = name.trimmingCharacters(in: .whitespaces), password = password, code = code
        if let p = Self.problem(name: name, password: password) { return state = .form(problem: p) }
        state = .sending
        task?.cancel()
        task = Task { [weak self, goggles] in
            do {
                try await goggles.send(name: name, password: password, code: code)
            } catch {
                if !Task.isCancelled { self?.state = .form(problem: Self.text(error)) }
                return
            }
            guard !Task.isCancelled else { return }
            self?.state = .joining(name)
            // as long as the page is open: the user may be in Settings, changing Wi-Fi, meanwhile
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.watchEvery * 1e9))
                if let why = try? await goggles.lastFailure(), !Task.isCancelled {
                    self?.state = .form(problem: Self.failure(why, name: name))
                    return
                }
            }
        }
    }

    static func text(_ e: Error) -> String {
        switch e as? NetworkSetup.Failure {
        case .unreachable:
            "The goggles did not answer. Join this device to the goggles' Wi-Fi, and on the goggles choose Set up from phone (More → tinkerglass → Mods → Network)."
        case .wrongCode: "That is not the code the goggles show. After 5 wrong codes it ends there: choose Set up from phone again for a new one."
        case .refused(let why): "The goggles refused it: \(why)."
        case .broken(let why): "It did not work: \(why)."
        case nil: "It did not work: \(e.localizedDescription)"
        }
    }

    static func failure(_ why: String, name: String) -> String {
        switch why {
        case "join": "The goggles could not join “\(name)”: wrong password, or out of their range. Their hotspot is back: correct it and send it again, with the same code."
        case "busy": "The goggles' own Wi-Fi is on. Turn it off in DJI's settings, then send it again."
        default: "The goggles could not join “\(name)”. Their Network page says why."
        }
    }
}
