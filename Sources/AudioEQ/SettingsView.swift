import AudioEQCore
import SwiftUI
import UniformTypeIdentifiers

enum SettingsSelection: Hashable {
    case profile(UUID)
    case devices
    case general
}

struct SettingsView: View {
    @Environment(AppState.self) private var state
    @State private var importing = false

    private var selection: Binding<SettingsSelection?> {
        Binding(get: { state.settingsSelection ?? .profile(state.currentProfile.id) },
                set: { state.settingsSelection = $0 })
    }

    var body: some View {
        NavigationSplitView {
            List(selection: selection) {
                Section("Profils EQ") {
                    ForEach(state.config.profiles) { p in
                        ProfileRow(profile: p).tag(SettingsSelection.profile(p.id))
                    }
                }
                Section("Réglages") {
                    Label("Appareils", systemImage: "hifispeaker.2").tag(SettingsSelection.devices)
                    Label("Général", systemImage: "gearshape").tag(SettingsSelection.general)
                }
            }
            .safeAreaInset(edge: .bottom) { sidebarFooter }
            .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 300)
        } detail: {
            switch selection.wrappedValue ?? .general {
            case .profile(let id):
                if let p = state.config.profile(id: id) { EQEditorView(profile: p) } else { EQEditorView(profile: state.currentProfile) }
            case .devices: DevicesView()
            case .general: GeneralView()
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .text]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let text = try String(contentsOf: url, encoding: .utf8)
                let name = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: " ParametricEQ", with: "")
                let p = state.addProfile(try AutoEqImporter.parse(text, name: name))
                state.settingsSelection = .profile(p.id)
            } catch {
                state.lastError = "Import : \(error.localizedDescription)"
            }
        }
    }

    private var sidebarFooter: some View {
        HStack {
            Menu {
                Button("Nouveau profil") {
                    let p = state.addProfile(EQProfile(name: "Nouveau profil", bands: [
                        EQBand(type: .lowShelf, frequency: 105, q: 0.7),
                        EQBand(frequency: 1000),
                        EQBand(type: .highShelf, frequency: 8000, q: 0.7),
                    ]))
                    state.settingsSelection = .profile(p.id)
                }
                Button("Importer un fichier AutoEq…") { importing = true }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Créer ou importer un profil")
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// Sidebar row: mini curve, name, and the outputs that use the profile.
struct ProfileRow: View {
    @Environment(AppState.self) private var state
    let profile: EQProfile

    private var usage: String {
        let names = state.config.devices.values
            .filter { $0.hasOutput && ($0.profileID ?? state.config.defaultProfileID) == profile.id }
            .map(\.name).sorted()
        switch names.count {
        case 0: return "Aucune sortie"
        case 1: return names[0]
        default: return "\(names.count) sorties"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            MiniCurve(profile: profile, active: profile.id == state.currentProfile.id, range: 12)
                .frame(width: 34, height: 20)
                .padding(3)
                .background(RoundedRectangle(cornerRadius: 5).fill(.quaternary.opacity(0.5)))
            VStack(alignment: .leading, spacing: 1) {
                Text(profile.name).lineLimit(1)
                Text(usage).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if profile.id == state.currentProfile.id, state.config.eqEnabled {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .help("Profil en cours d'écoute")
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Devices

struct DevicesView: View {
    @Environment(AppState.self) private var state

    private var connected: [String: AudioDevice] {
        Dictionary(state.devices.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func sorted(_ filter: (DeviceSettings) -> Bool) -> [(String, DeviceSettings)] {
        let live = connected
        return state.config.devices.filter { filter($0.value) }.sorted { a, b in
            let ca = live[uid(ofKey: a.key)] != nil, cb = live[uid(ofKey: b.key)] != nil
            if ca != cb { return ca }
            return a.value.name.localizedCompare(b.value.name) == .orderedAscending
        }
    }

    private func uid(ofKey key: String) -> String { String(key.split(separator: "#").first ?? Substring(key)) }

    private func binding<T>(_ key: String, _ kp: WritableKeyPath<DeviceSettings, T>) -> Binding<T> {
        Binding(get: { state.config.devices[key]![keyPath: kp] }, set: { state.config.devices[key]![keyPath: kp] = $0 })
    }

    var body: some View {
        Form {
            Section {
                ForEach(sorted(\.hasOutput), id: \.0) { key, settings in
                    row(key: key, settings: settings, input: false) {
                        Picker("Profil EQ", selection: Binding(
                            get: { settings.profileID ?? state.config.defaultProfileID },
                            set: { state.assignProfile($0, toOutputKey: key) })) {
                            ForEach(state.config.profiles) { Text($0.name).tag($0.id) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .frame(width: 170, alignment: .leading)
                        Toggle("Bascule auto", isOn: binding(key, \.autoSwitchOutput))
                            .toggleStyle(.switch).labelsHidden().controlSize(.small)
                            .frame(width: 56)
                    }
                }
            } header: {
                columnHeader("Sorties", middle: "Profil EQ", middleWidth: 170)
            }

            Section {
                ForEach(sorted(\.hasInput), id: \.0) { key, settings in
                    row(key: key, settings: settings, input: true) {
                        GainSlider(uid: key, showsLabel: false)
                            .frame(width: 170)
                            .disabled(!state.driverInstalled)
                        Toggle("Bascule auto", isOn: binding(key, \.autoSwitchInput))
                            .toggleStyle(.switch).labelsHidden().controlSize(.small)
                            .frame(width: 56)
                    }
                }
            } header: {
                columnHeader("Entrées", middle: "Gain", middleWidth: 170)
            } footer: {
                Text("Avec du gain, le micro passe par « AudioEQ Mic », qui devient l'entrée par défaut. La bascule auto est coupée pour le micro des AirPods : l'utiliser fait passer leur son en qualité « appel ».")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Appareils")
    }

    private func columnHeader(_ title: String, middle: String, middleWidth: CGFloat) -> some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer()
            Text(middle).frame(width: middleWidth, alignment: .leading)
            Text("Auto").frame(width: 56)
            Color.clear.frame(width: 16)
        }
    }

    private func row<Controls: View>(key: String, settings: DeviceSettings, input: Bool,
                                     @ViewBuilder controls: () -> Controls) -> some View {
        let dev = connected[uid(ofKey: key)]
        let isCurrent = input ? state.micSource?.uid == key : state.currentOutput?.outputKey == key
        return HStack(spacing: 12) {
            IconBadge(symbol: DeviceSymbol.name(for: dev, name: settings.name, input: input),
                      style: dev == nil ? .off : isCurrent ? .accent : .neutral, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(settings.name).lineLimit(1)
                Text(dev == nil ? "Déconnecté" : isCurrent ? "Connecté · en cours" : "Connecté")
                    .font(.caption)
                    .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
            }
            Spacer(minLength: 8)
            controls()
            Button { state.config.devices[key] = nil } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(.tertiary)
                .help("Oublier cet appareil")
                .opacity(dev == nil ? 1 : 0)
                .disabled(dev != nil)
                .frame(width: 16)
        }
        .opacity(dev == nil ? 0.7 : 1)
    }
}

// MARK: - General

struct GeneralView: View {
    @Environment(AppState.self) private var state
    @State private var launchAtLogin = false
    @State private var confirmUninstall = false

    var body: some View {
        Form {
            Section("Démarrage et bascule") {
                Toggle("Lancer AudioEQ à l'ouverture de session", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, v in state.launchAtLogin = v }
                Toggle(isOn: Binding(get: { state.config.autoSwitchEnabled }, set: { state.config.autoSwitchEnabled = $0 })) {
                    Text("Basculer automatiquement sur les nouveaux appareils")
                    Text("Le réglage « Auto » de chaque appareil s'applique en plus, dans Appareils.")
                }
                Picker("Profil des nouvelles sorties", selection: Binding(
                    get: { state.config.defaultProfileID }, set: { state.config.defaultProfileID = $0; state.applyOutput() })) {
                    ForEach(state.config.profiles) { Text($0.name).tag($0.id) }
                }
            }

            Section {
                HStack(spacing: 12) {
                    IconBadge(symbol: state.driverInstalled ? (state.driverUpdateAvailable ? "arrow.down.circle" : "checkmark")
                                                            : "exclamationmark.triangle",
                              style: !state.driverInstalled ? .off : state.driverUpdateAvailable ? .neutral : .accent, size: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("AudioEQ Mic")
                        Text(!state.driverInstalled ? "Non installé : le boost micro est indisponible."
                             : state.driverUpdateAvailable ? "Une version plus récente est disponible." : "Installé et à jour")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if state.driverBusy {
                        ProgressView().controlSize(.small)
                    } else if state.driverInstalled {
                        if state.driverUpdateAvailable {
                            Button("Mettre à jour…") { state.installDriver() }.buttonStyle(.borderedProminent)
                        } else {
                            Button("Réinstaller…") { state.installDriver() }
                        }
                        Button("Désinstaller…", role: .destructive) { confirmUninstall = true }
                    } else {
                        Button("Installer…") { state.installDriver() }.buttonStyle(.borderedProminent)
                    }
                }
            } header: {
                Text("Pilote du micro virtuel")
                    .onAppear { state.recheckDriverVersion() }
            } footer: {
                Text("macOS demande ton mot de passe administrateur. Le son se coupe une seconde pendant que Core Audio redémarre.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("État") {
                status("Sortie", state.currentOutput?.outputDisplayName ?? "—")
                status("Égaliseur", !state.config.eqEnabled ? "Coupé" : state.outputRunning ? "Actif" : "En attente",
                       ok: state.outputRunning)
                status("Micro source", state.micSource?.name ?? "—")
                status("Entrée par défaut de macOS", state.defaultInput?.name ?? "—")
                status("Boost micro", state.micBoostRunning ? "En cours" : "En attente", ok: state.micBoostRunning)
                if let e = state.lastError {
                    Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Général")
        .onAppear { launchAtLogin = state.launchAtLogin }
        .confirmationDialog("Désinstaller le pilote AudioEQ Mic ?", isPresented: $confirmUninstall) {
            Button("Désinstaller", role: .destructive) { state.uninstallDriver() }
        } message: {
            Text("Les apps réglées sur « AudioEQ Mic » repasseront sur un autre micro, et le boost ne sera plus disponible.")
        }
    }

    private func status(_ label: String, _ value: String, ok: Bool? = nil) -> some View {
        LabeledContent(label) {
            HStack(spacing: 6) {
                if let ok { Circle().fill(ok ? Color.green : Color.secondary.opacity(0.4)).frame(width: 7, height: 7) }
                Text(value)
            }
        }
    }
}
