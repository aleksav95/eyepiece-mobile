// The sheet of SetupModel: what to do on the goggles, the network, the code, and what comes next.
import SwiftUI

struct SetupSheet: View {
    @ObservedObject var setup: SetupModel
    /// Closes the sheet and looks for the goggles on the new network.
    let find: () -> Void
    @FocusState private var field: Field?
    private enum Field { case name, password, code }

    var body: some View {
        NavigationStack {
            Form {
                if case .joining(let name) = setup.state { joining(name) } else { form }
            }
            .formStyle(.grouped)
            .navigationTitle("Goggles' Wi-Fi")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { setup.shown = false } }
            }
        }
        #if os(macOS)
        .frame(width: 460, height: 520)
        #endif
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var form: some View {
        Section {
            step(1, "On the goggles: More → tinkerglass → Mods → Network, then Set up from phone. They show a 6-digit code.")
            step(2, "Join this device to the goggles' Wi-Fi (tinkerglass, unless you renamed it).")
        }
        Section("Network to join") {
            TextField("Name", text: $setup.name)
                .autocorrectionDisabled()
                .focused($field, equals: .name)
                .submitLabel(.next)
                .onSubmit { field = .password }
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            SecureField("Password (empty if it has none)", text: $setup.password)
                .focused($field, equals: .password)
                #if os(iOS)
                .keyboardType(.asciiCapable)
                #endif
        }
        Section {
            TextField("6 digits", text: $setup.code)
                .font(.title2.monospacedDigit())
                .focused($field, equals: .code)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
        } header: {
            Text("Code on the goggles")
        } footer: {
            Text("The password goes to the goggles encrypted, and this app does not keep it.")
        }
        if case .form(let problem?) = setup.state {
            Section {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
        Section {
            Button {
                field = nil
                setup.send()
            } label: {
                HStack {
                    Text(setup.state == .sending ? "Sending…" : "Send to the goggles")
                    if setup.state == .sending {
                        Spacer()
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .disabled(!setup.canSend)
        }
    }

    @ViewBuilder private func joining(_ name: String) -> some View {
        Section {
            Label { Text("The goggles are joining “\(name)”") } icon: { ProgressView().controlSize(.small) }
                .font(.headline)
            Text("This takes up to half a minute. If it fails, their hotspot comes back, and this page says why once this device is on it again.")
                .foregroundStyle(.secondary)
        }
        Section("Then") {
            step(1, "Put this device on “\(name)” (Settings → Wi-Fi).")
            step(2, "On the goggles, switch Screen Cast on again: it stops when they change network.")
            step(3, "Find the goggles.")
        }
        Section {
            Button("Find goggles") {
                setup.shown = false
                find()
            }
            Button("Change the network") { setup.again() }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)").font(.callout.monospacedDigit().weight(.semibold)).frame(width: 18)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.secondary)
    }
}
