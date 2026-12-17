// How the picture fills the phone: cropped to fill the screen, and turned to landscape while
// watching (for a phone on a stand). Both are remembered between launches.
import AVFoundation
import SwiftUI
import UIKit

final class ViewOptions: ObservableObject {
    private let layer: AVSampleBufferDisplayLayer
    private let defaults = UserDefaults.standard

    @Published var fill: Bool { didSet { defaults.set(fill, forKey: "view.fill"); applyFill() } }
    @Published var landscape: Bool { didSet { defaults.set(landscape, forKey: "view.landscape"); applyOrientation() } }
    private var watching = false

    init(layer: AVSampleBufferDisplayLayer) {
        self.layer = layer
        fill = defaults.bool(forKey: "view.fill")
        landscape = defaults.bool(forKey: "view.landscape")
        applyFill()
    }

    /// The connect screen keeps every orientation: landscape applies only while a session runs.
    func setWatching(_ on: Bool) {
        guard on != watching else { return }
        watching = on
        applyOrientation()
    }

    private func applyFill() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        CATransaction.commit()
    }

    private func applyOrientation() {
        let mask: UIInterfaceOrientationMask = landscape && watching ? .landscape : OrientationLock.free
        guard mask != OrientationLock.mask else { return }
        OrientationLock.mask = mask
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for w in scene.windows { w.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
            // iPad split view and Stage Manager may refuse; the picture then stays as it is
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        }
    }
}

/// What the app delegate reports to UIKit (iOS reads it on every rotation).
enum OrientationLock {
    static var free: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }
    static var mask: UIInterfaceOrientationMask = free
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationLock.mask
    }
}

// Two buttons rather than a menu: the panel hides itself after a few seconds, and a menu opened
// from it then loses its actions. A toggle styled as a button looked the same on and off here.
struct ViewOptionButtons: View {
    @ObservedObject var options: ViewOptions

    var body: some View {
        OptionButton(title: "Fill", icon: "arrow.up.left.and.arrow.down.right", spoken: "Fill the screen", on: $options.fill)
        OptionButton(title: "Landscape", icon: "rotate.right", spoken: "Landscape while watching", on: $options.landscape)
    }
}

struct OptionButton: View {
    let title: String, icon: String, spoken: String
    @Binding var on: Bool

    var body: some View {
        let b = Button { on.toggle() } label: { Label(title, systemImage: icon) }
        Group {
            if on { b.buttonStyle(.borderedProminent) } else { b.buttonStyle(.bordered) }
        }
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
