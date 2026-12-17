// The app's screens, shared by the iOS app and the macOS harness: a connect screen (address,
// Find goggles, recent addresses, what to do on the goggles) and the stream screen (the picture,
// with a panel of numbers and controls that a tap shows and hides).
import AVFoundation
import SwiftUI
import TinkerglassCore
import TinkerglassVideo

public struct ViewerRootView: View {
    @ObservedObject var model: ViewerModel
    /// Extra controls for the stream screen's panel (the iOS app adds picture-in-picture).
    var extraControls: AnyView

    public init(model: ViewerModel, extraControls: AnyView = AnyView(EmptyView())) {
        self.model = model
        self.extraControls = extraControls
    }

    public var body: some View {
        Group {
            if model.phase.hasSession {
                StreamScreen(model: model, extraControls: extraControls)
            } else {
                // a clip can finish saving after the session has ended (Disconnect while recording)
                ConnectScreen(model: model).overlay(alignment: .bottom) { NoteToast(note: model.note).padding(.bottom, 24) }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// Shows the model's latest note (a clip saved, or why not) for a few seconds.
struct NoteToast: View {
    let note: ViewerModel.Note?
    @StateObject private var shown = ToastState()

    var body: some View {
        Group {
            if let n = shown.note {
                Text(n.text)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.horizontal)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onTapGesture { withAnimation { shown.note = nil } }
            }
        }
        .onChange(of: note) { _, n in
            guard let n else { return }
            withAnimation { shown.note = n }
            shown.hide?.cancel()
            let w = DispatchWorkItem { [shown] in withAnimation { if shown.note == n { shown.note = nil } } }
            shown.hide = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: w)
        }
    }
}

final class ToastState: ObservableObject {
    @Published var note: ViewerModel.Note?
    var hide: DispatchWorkItem?
}

/// Red dot and running time while recording; stays on screen when the panel hides.
struct RecordingBadge: View {
    let recording: ViewerModel.Recording

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Color.red).frame(width: 9, height: 9)
            switch recording {
            case .waiting: Text("Starting at the next key frame…")
            case .on(let since): Text(since, style: .timer).monospacedDigit()
            case .saving: Text("Saving…")
            case .off: EmptyView()
            }
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Recording")
    }
}

// MARK: connect

struct ConnectScreen: View {
    @ObservedObject var model: ViewerModel
    @StateObject private var setup = SetupModel()
    @FocusState private var editing: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    TinkerglassLogo()
                    Text("Watch the goggles' Screen Cast on this device.").foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Goggles address").font(.headline)
                    HStack {
                        TextField("192.168.4.1", text: $model.address)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            .focused($editing)
                            .onSubmit { model.connect() }
                            #if os(iOS)
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.never)
                            #endif
                        Button("Connect") { editing = false; model.connect() }
                            .buttonStyle(.borderedProminent)
                    }
                    HStack {
                        Button {
                            editing = false
                            model.find()
                        } label: {
                            Label(model.phase == .finding ? "Looking…" : "Find goggles", systemImage: "dot.radiowaves.left.and.right")
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.phase == .finding)
                        if model.phase == .finding { ProgressView().controlSize(.small) }
                    }
                    Button { editing = false; setup.open() } label: {
                        Label("Put the goggles on your Wi-Fi…", systemImage: "wifi")
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.phase == .finding)
                }

                if case .ended(let why) = model.phase {
                    Label(why, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !model.recent.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Recent").font(.headline)
                        ForEach(model.recent, id: \.self) { a in
                            Button {
                                model.address = a
                                model.connect()
                            } label: {
                                Label(a, systemImage: "clock.arrow.circlepath").frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Before you connect").font(.headline)
                    step(1, "On the goggles: More → tinkerglass → Mods → Network, and switch it on (hotspot, or a network they join).")
                    step(2, "Then switch Screen Cast on (More → tinkerglass → Mods → Screen Cast).")
                    step(3, "Join this device to the goggles' Wi-Fi (on their hotspot they are 192.168.4.1). iOS may say the network has no internet: stay on it.")
                    step(4, "Allow Local Network when iOS asks. One viewer at a time: close Screen Cast on other devices.")
                }
                .font(.callout)
                .foregroundStyle(.secondary)

                Text("The stream has no password or encryption: anyone on the same network can watch it.")
                    .font(.footnote).foregroundStyle(.tertiary)
            }
            .padding(24)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $setup.shown) {
            SetupSheet(setup: setup) { model.find() }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)").font(.callout.monospacedDigit().weight(.semibold)).frame(width: 18)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: stream

struct StreamScreen: View {
    @ObservedObject var model: ViewerModel
    var extraControls: AnyView
    var leaveTitle = "Disconnect"
    // @State is a macro in current SDKs, which the Command Line Tools cannot expand; an
    // ObservableObject works with both them and Xcode.
    @StateObject private var ui = PanelState()
    private var panel: Bool { ui.visible }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoSurface(layer: model.renderer.layer).ignoresSafeArea()

            switch model.phase {
            case .connecting(let to):
                status("Connecting to \(to)…", spinner: true)
            case .retrying(let why, let s):
                status("\(why)\nTrying again in \(s) s…", spinner: true)
            default:
                EmptyView()
            }

            VStack(alignment: .leading, spacing: 8) {
                if panel { header.transition(.opacity) }
                if model.recording != .off { RecordingBadge(recording: model.recording) }
                Spacer()
                // above the panel, so it never covers its buttons
                NoteToast(note: model.note).frame(maxWidth: .infinity)
                if panel { controls.transition(.opacity) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .contentShape(Rectangle())
        .onTapGesture { toggle() }
        .onAppear { scheduleHide() }
        #if os(iOS)
        .statusBarHidden(!panel)
        .persistentSystemOverlays(panel ? .automatic : .hidden)
        #endif
    }

    private func toggle() {
        withAnimation(.easeInOut(duration: 0.2)) { ui.visible.toggle() }
        scheduleHide()
    }

    private func scheduleHide() {
        ui.hideTask?.cancel()
        guard ui.visible else { return }
        let w = DispatchWorkItem { [ui, model] in withAnimation { if model.phase == .live { ui.visible = false } } }
        ui.hideTask = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: w)
    }

    private func status(_ text: String, spinner: Bool) -> some View {
        VStack(spacing: 12) {
            if spinner { ProgressView().controlSize(.large) }
            Text(text).multilineTextAlignment(.center).font(.callout)
        }
        .padding(20)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(40)
    }

    private var header: some View {
        let s = model.stats
        return HStack(spacing: 10) {
            Circle().fill(model.phase == .live ? Color.green : Color.orange).frame(width: 8, height: 8)
            Text(model.phase == .live ? "Live" : "Waiting").font(.caption.weight(.semibold))
            Text(s.size).font(.caption.monospacedDigit())
            Text(String(format: "%.0f fps", s.fps)).font(.caption.monospacedDigit())
            if let p = s.latencyP50 { Text(String(format: "%.0f ms", p)).font(.caption.monospacedDigit()) }
            Spacer()
            Text(s.endpoint).font(.caption.monospaced()).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            StatsGrid(stats: model.stats)
            // a phone held upright has no room for every label: the buttons after Disconnect
            // then show only their icons
            ViewThatFits(in: .horizontal) {
                buttons(compact: false)
                buttons(compact: true)
            }
            .lineLimit(1)
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension StreamScreen {
    @ViewBuilder
    func buttons(compact: Bool) -> some View {
        let more = Group { recordButton; extraControls }
        HStack {
            Button(role: .destructive) { model.disconnect() } label: { Label(leaveTitle, systemImage: "xmark.circle") }
                .buttonStyle(.borderedProminent).tint(.red)
            if compact { more.labelStyle(.iconOnly) } else { more }
            Spacer(minLength: 0)
        }
    }

    var recordButton: some View {
        let r = model.recording
        let title: String, icon: String
        switch r {
        case .off: (title, icon) = ("Record", "record.circle")
        case .waiting, .on: (title, icon) = ("Stop", "stop.circle.fill")
        case .saving: (title, icon) = ("Saving…", "arrow.down.circle")
        }
        return Button { model.toggleRecording() } label: { Label(title, systemImage: icon) }
            .buttonStyle(.bordered)
            .tint(r == .off ? nil : Color.red)
            .disabled(r == .saving || (r == .off && model.phase != .live))
    }
}

final class PanelState: ObservableObject {
    @Published var visible = true
    var hideTask: DispatchWorkItem?
}

struct StatsGrid: View {
    let stats: ViewerModel.Stats

    private func ms(_ v: Double?) -> String { v.map { String(format: "%.0f ms", $0) } ?? "–" }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
            row("Picture", stats.size, "Frame rate", String(format: "%.1f fps", stats.fps))
            row("Bitrate", String(format: "%.1f Mbit/s", stats.mbit), "Key frames", "\(stats.keyFrames)")
            row("Latency p50", ms(stats.latencyP50), "p95", ms(stats.latencyP95))
            row("Round trip", ms(stats.rttMs), "Bridge lag", ms(stats.bridgeLagMs))
            row("Dropped here", "\(stats.shownDropped)", "at goggles", "\(stats.bridgeDropped)/s")
            row("Reconnects", "\(stats.reconnects)", "Decoder resets", "\(stats.rendererErrors)")
        }
        .font(.caption.monospacedDigit())
    }

    private func row(_ a: String, _ av: String, _ b: String, _ bv: String) -> some View {
        GridRow {
            Text(a).foregroundStyle(.secondary)
            Text(av)
            Text(b).foregroundStyle(.secondary)
            Text(bv)
        }
    }
}

// MARK: the picture

#if os(iOS)
import UIKit

final class LayerHostView: UIView {
    var hosted: CALayer? {
        didSet {
            oldValue?.removeFromSuperlayer()
            if let hosted { layer.addSublayer(hosted) }
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hosted?.frame = bounds
        CATransaction.commit()
    }
}

struct VideoSurface: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    func makeUIView(context: Context) -> LayerHostView {
        let v = LayerHostView()
        v.backgroundColor = .black
        v.hosted = layer
        return v
    }
    func updateUIView(_ v: LayerHostView, context: Context) {
        if v.hosted !== layer { v.hosted = layer }
    }
}
#elseif os(macOS)
import AppKit

final class LayerHostView: NSView {
    var hosted: CALayer? {
        didSet {
            oldValue?.removeFromSuperlayer()
            wantsLayer = true
            if let hosted { layer?.addSublayer(hosted) }
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hosted?.frame = bounds
        CATransaction.commit()
    }
}

struct VideoSurface: NSViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    func makeNSView(context: Context) -> LayerHostView {
        let v = LayerHostView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.black.cgColor
        v.hosted = layer
        return v
    }
    func updateNSView(_ v: LayerHostView, context: Context) {
        if v.hosted !== layer { v.hosted = layer }
    }
}
#endif
