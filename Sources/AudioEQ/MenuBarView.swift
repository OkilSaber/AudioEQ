import AudioEQCore
import SwiftUI

struct MenuBarView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 10) {
            outputCard
            inputCard
            Toggle(isOn: Binding(get: { state.config.autoSwitchEnabled }, set: { state.config.autoSwitchEnabled = $0 })) {
                Label("Basculer sur les nouveaux appareils", systemImage: "arrow.triangle.swap")
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .padding(.horizontal, 4)

            if let err = state.lastError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()
            HStack {
                Button { openSettings() } label: { Label("Réglages…", systemImage: "gearshape") }
                    .keyboardShortcut(",")
                Spacer()
                Button { NSApp.terminate(nil) } label: { Label("Quitter", systemImage: "power") }
                    .keyboardShortcut("q")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
        }
        .padding(12)
        .frame(width: 320)
    }

    private func openSettings() {
        openWindow(id: "settings")
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Output

    private var outputCard: some View {
        Card {
            HStack(spacing: 10) {
                deviceMenu(symbol: DeviceSymbol.name(for: state.currentOutput, name: state.currentOutput?.outputDisplayName ?? "", input: false),
                           active: state.config.eqEnabled,
                           title: state.currentOutput?.outputDisplayName ?? "Aucune sortie",
                           subtitle: state.config.eqEnabled ? (state.outputRunning ? "Sortie · EQ actif" : "Sortie · EQ en attente") : "Sortie · EQ coupé") {
                    ForEach(state.outputDevices) { dev in
                        Toggle(dev.outputDisplayName, isOn: Binding(
                            get: { state.currentOutput?.outputKey == dev.outputKey },
                            set: { _ in state.selectOutput(dev) }))
                    }
                }
                Toggle("EQ", isOn: Binding(get: { state.config.eqEnabled }, set: { state.setEQEnabled($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .help("Activer ou couper l'égaliseur")
            }

            if let out = state.currentOutput {
                Menu {
                    Picker("Profil", selection: Binding(
                        get: { state.currentProfile.id },
                        set: { state.assignProfile($0, toOutputKey: out.outputKey) })) {
                        ForEach(state.config.profiles) { Text($0.name).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Button("Modifier le profil…") {
                        state.editingProfileID = state.currentProfile.id
                        state.settingsSelection = .profile(state.currentProfile.id)
                        openSettings()
                    }
                } label: {
                    HStack(spacing: 10) {
                        MiniCurve(profile: state.currentProfile, active: state.config.eqEnabled)
                            .frame(width: 72, height: 26)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Profil").font(.caption).foregroundStyle(.secondary)
                            Text(state.currentProfile.name).font(.callout.weight(.medium)).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.6)))
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .disabled(!state.config.eqEnabled)
                .opacity(state.config.eqEnabled ? 1 : 0.55)
            }

            if state.outputRunning {
                MeterView { state.outputEngine.processor.peak }
            }
        }
    }

    // MARK: Input

    private var micSubtitle: String {
        guard let src = state.micSource else { return "Micro" }
        if !state.driverInstalled { return "Micro · boost indisponible" }
        if state.micBoostRunning { return "Micro · boost actif" }
        return state.micGain(for: src.uid) > 0.05 ? "Micro · boost prêt" : "Micro · sans boost"
    }

    private var inputCard: some View {
        Card {
            let src = state.micSource
            let boosted = src.map { state.driverInstalled && state.micGain(for: $0.uid) > 0.05 } ?? false
            deviceMenu(symbol: DeviceSymbol.name(for: src, name: src?.name ?? "", input: true),
                       active: boosted,
                       title: src?.name ?? state.defaultInput?.name ?? "Aucun micro",
                       subtitle: micSubtitle) {
                ForEach(state.inputDevices) { dev in
                    Toggle(dev.name, isOn: Binding(get: { state.micSource?.uid == dev.uid }, set: { _ in state.selectInput(dev) }))
                }
            }

            if let src {
                if state.driverInstalled {
                    GainSlider(uid: src.uid)
                    if state.micBoostRunning {
                        MeterView { state.micEngine.processor.peak }
                    } else if boosted {
                        Text("S'active dès qu'une app utilise « AudioEQ Mic ».")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if state.driverUpdateAvailable {
                        driverButton(state.driverBusy ? "Mise à jour…" : "Mettre à jour le pilote…")
                    }
                } else {
                    Text("Le boost micro nécessite le pilote AudioEQ Mic.")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    driverButton(state.driverBusy ? "Installation…" : "Installer le pilote…")
                }
            }
        }
    }

    private func driverButton(_ title: String) -> some View {
        Button { state.installDriver() } label: { Label(title, systemImage: "arrow.down.circle").frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(state.driverBusy)
    }

    // MARK: Shared

    /// Icon + name + status; clicking it opens the device list.
    private func deviceMenu<Items: View>(symbol: String, active: Bool, title: String, subtitle: String,
                                         @ViewBuilder items: () -> Items) -> some View {
        Menu {
            items()
        } label: {
            HStack(spacing: 10) {
                IconBadge(symbol: symbol, active: active, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(title).font(.body.weight(.semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
    }
}

/// Grouped block in the style of Control Center modules.
struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary.opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator.opacity(0.5)))
    }
}
