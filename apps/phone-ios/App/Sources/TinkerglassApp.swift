// The iOS app: tinkerglass' web app (WebScreen) with what iOS gives no web page (NativeBridge),
// and v1's viewer for the picture, plus what only an iPhone needs: the screen
// stays on while watching, picture-in-picture, recordings saved to Photos, the fill and landscape
// options, and leaving the session when the app goes to the background without PiP (the goggles
// stream to one viewer at a time; coming back reconnects).
import AVFoundation
import SwiftUI
import TinkerglassViewer
import UIKit

final class AppState: ObservableObject {
    let model = ViewerModel()
    lazy var pip = PiPController(layer: model.renderer.layer)
    lazy var view = ViewOptions(layer: model.renderer.layer)
    @MainActor lazy var bridge = NativeBridge(model: model)
    private let saver = PhotosClipSaver()

    init() { model.clipSaver = saver }
}

@main
struct TinkerglassApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state = AppState()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Picture-in-picture needs an active playback audio session (the stream has no sound).
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
    }

    var body: some Scene {
        WindowGroup {
            Root(state: state, pip: state.pip, model: state.model, bridge: state.bridge)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                guard !state.pip.isActive else { break }
                // iOS suspends the app right away: ask for a moment so the QUIT gets out and the
                // goggles' one viewer slot is free at once (seen in the simulator: without it the
                // QUIT left only when the app came back).
                let task = UIApplication.shared.beginBackgroundTask(withName: "tinkerglass.leave")
                state.model.didEnterBackground()
                // (a recording is closed in this time too; PhotosClipSaver holds its own task while it saves)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { UIApplication.shared.endBackgroundTask(task) }
            case .active:
                state.model.didBecomeActive()
            default:
                break
            }
        }
    }
}

struct Root: View {
    let state: AppState
    @ObservedObject var pip: PiPController
    @ObservedObject var model: ViewerModel
    @ObservedObject var bridge: NativeBridge

    var body: some View {
        WebScreen(bridge: bridge)
            // the page's own background (app.css --bg), under the status bar too
            .background(Color("PageBackground").ignoresSafeArea())
            .ignoresSafeArea(.container, edges: .bottom)
            .fullScreenCover(isPresented: $bridge.watching) {
                WatchScreen(model: model, extraControls: AnyView(HStack {
                    PiPButton(pip: pip)
                    ViewOptionButtons(options: state.view)
                })) { bridge.watching = false }
            }
            .sheet(isPresented: $bridge.settingUp) {
                WifiSetupScreen { bridge.setupFinished(find: $0) }
            }
            .onChange(of: model.phase) { _, phase in
                UIApplication.shared.isIdleTimerDisabled = phase.hasSession
                state.view.setWatching(phase.hasSession)
                if phase.hasSession { try? AVAudioSession.sharedInstance().setActive(true) }
                if !phase.hasSession && pip.isActive { pip.stop() }
            }
    }
}

struct PiPButton: View {
    @ObservedObject var pip: PiPController

    var body: some View {
        if pip.isSupported {
            Button { pip.toggle() } label: {
                Label(pip.isActive ? "Back to the app" : "Picture in Picture",
                      systemImage: pip.isActive ? "pip.exit" : "pip.enter")
            }
            .buttonStyle(.bordered)
            .disabled(!pip.isPossible && !pip.isActive)
        }
    }
}
