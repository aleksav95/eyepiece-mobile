// swift-tools-version:6.0
// Tinkerglass iPhone viewer for Screen Cast's network stream (mods/screencast, wire format in
// mods/screencast/bridge/bridge.h). The libraries build for iOS and macOS; the iOS app itself is
// App/ plus project.yml (XcodeGen). The macOS executables exist so the same code can be tested on a
// Mac without Xcode: tgcast-check (headless) and TinkerglassViewerMac (the app's views in a window).
import PackageDescription

let package = Package(
    name: "TinkerglassPhone",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "TinkerglassCore", targets: ["TinkerglassCore"]),
        .library(name: "TinkerglassNet", targets: ["TinkerglassNet"]),
        .library(name: "TinkerglassVideo", targets: ["TinkerglassVideo"]),
        .library(name: "TinkerglassViewer", targets: ["TinkerglassViewer"]),
        .executable(name: "tgcast-check", targets: ["tgcast-check"]),
        .executable(name: "TinkerglassViewerMac", targets: ["TinkerglassViewerMac"]),
    ],
    targets: [
        // Pure Swift, Foundation only: wire format, H.264 framing, queue, clock, stats, discovery maths.
        .target(name: "TinkerglassCore"),
        // Network.framework TCP client, BSD-socket UDP discovery, reconnect policy, Wi-Fi setup of the goggles (CryptoKit).
        .target(name: "TinkerglassNet", dependencies: ["TinkerglassCore"]),
        // CoreMedia / VideoToolbox / AVFoundation: sample buffers, decoder, display-layer renderer.
        .target(name: "TinkerglassVideo", dependencies: ["TinkerglassCore"]),
        // The app's model and SwiftUI views, shared by the iOS app and the macOS harness.
        .target(name: "TinkerglassViewer", dependencies: ["TinkerglassCore", "TinkerglassNet", "TinkerglassVideo"]),
        .executableTarget(name: "tgcast-check", dependencies: ["TinkerglassCore", "TinkerglassNet", "TinkerglassVideo", "TinkerglassViewer"]),
        .executableTarget(name: "TinkerglassViewerMac", dependencies: ["TinkerglassViewer"]),
        .testTarget(name: "TinkerglassCoreTests", dependencies: ["TinkerglassCore"]),
        .testTarget(name: "TinkerglassNetTests", dependencies: ["TinkerglassCore", "TinkerglassNet"]),
        .testTarget(name: "TinkerglassViewerTests", dependencies: ["TinkerglassViewer"]),
        .testTarget(
            name: "TinkerglassVideoTests",
            dependencies: ["TinkerglassCore", "TinkerglassVideo"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
