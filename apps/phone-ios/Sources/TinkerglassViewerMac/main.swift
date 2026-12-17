// The iPhone app's screens in a Mac window, for trying the app without Xcode or an iPhone:
//   swift run TinkerglassViewerMac [--address=127.0.0.1] [--connect] [--clips=FOLDER]
// Recordings go to FOLDER, by default ~/Movies/tinkerglass.
// It uses the same model, views, network and video code as App/; only the window and the view
// that hosts the video layer differ (NSView instead of UIView).
import AppKit
import SwiftUI
import TinkerglassViewer

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = ViewerModel(defaults: UserDefaults(suiteName: "tinkerglass.viewer.mac") ?? .standard)
    var window: NSWindow!

    func applicationDidFinishLaunching(_ note: Notification) {
        model.extraDiscoveryHosts = ["127.0.0.1"]
        var clips = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("tinkerglass")
        for a in CommandLine.arguments.dropFirst() {
            if a.hasPrefix("--address=") { model.address = String(a.dropFirst(10)) }
            if a.hasPrefix("--clips=") { clips = URL(fileURLWithPath: String(a.dropFirst(8))) }
        }
        model.clipSaver = FolderClipSaver(folder: clips)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "tinkerglass viewer (macOS harness)"
        window.contentView = NSHostingView(rootView: ViewerRootView(model: model))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if CommandLine.arguments.contains("--connect") { model.connect() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ note: Notification) { model.disconnect() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
