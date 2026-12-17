// What v2 shows over the web app: the stream on its own, and the Wi-Fi setup sheet. The screens
// are v1's.
import SwiftUI

public struct WatchScreen: View {
    @ObservedObject var model: ViewerModel
    let extraControls: AnyView
    let close: () -> Void

    public init(model: ViewerModel, extraControls: AnyView, close: @escaping () -> Void) {
        self.model = model
        self.extraControls = extraControls
        self.close = close
    }

    public var body: some View {
        Group {
            if case .ended(let why) = model.phase {
                VStack(spacing: 16) {
                    Text(why).multilineTextAlignment(.center)
                    HStack {
                        Button("Back", action: close).buttonStyle(.bordered)
                        Button("Try again") { model.connect() }.buttonStyle(.borderedProminent)
                    }
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.ignoresSafeArea())
            } else {
                StreamScreen(model: model, extraControls: extraControls, leaveTitle: "Close")
            }
        }
        .preferredColorScheme(.dark)
        // the site's teal, dark enough for the white text of a filled button
        .tint(Color(red: 0x1f / 255, green: 0x9a / 255, blue: 0x8b / 255))
        // Close in the panel ends the session: back to the web app
        .onChange(of: model.phase) { _, p in if p == .idle { close() } }
    }
}

/// The setup sheet with a model of its own. `done(true)`: look for the goggles on their new network.
public struct WifiSetupScreen: View {
    @StateObject private var setup = SetupModel()
    let done: (Bool) -> Void

    public init(done: @escaping (Bool) -> Void) { self.done = done }

    public var body: some View {
        SetupSheet(setup: setup) { done(true) }
            .onAppear { setup.open() }
            .onChange(of: setup.shown) { _, on in if !on { done(false) } }
    }
}
