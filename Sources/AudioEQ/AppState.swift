import AVFoundation
import AudioEQCore
import CoreAudio
import Foundation
import Observation
import ServiceManagement
import os

let log = Logger(subsystem: "com.audioeq.app", category: "main")

enum Store {
    static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AudioEQ")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("config.json")
    }

    static func load() -> AppConfig {
        guard let data = try? Data(contentsOf: url), let cfg = try? JSONDecoder().decode(AppConfig.self, from: data) else { return AppConfig() }
        return cfg
    }

    static func save(_ config: AppConfig) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(config) { try? data.write(to: url, options: .atomic) }
    }
}

@MainActor
@Observable
final class AppState {
    var config: AppConfig { didSet { scheduleSave() } }
    private(set) var devices: [AudioDevice] = []
    private(set) var currentOutput: AudioDevice?
    private(set) var defaultInput: AudioDevice?
    private(set) var micSource: AudioDevice?
    private(set) var driverInstalled = false
    private(set) var micBoostRunning = false
    private(set) var outputRunning = false
    private(set) var driverBusy = false
    private(set) var driverUpdateAvailable = false
    var lastError: String?
    var editingProfileID: UUID = EQProfile.flatID
    /// Page shown in the settings window (the menu can jump straight to a profile).
    var settingsSelection: SettingsSelection? = nil

    @ObservationIgnored let outputEngine = OutputEQEngine()
    @ObservationIgnored let micEngine = MicBoostEngine()
    @ObservationIgnored private let monitor = DeviceMonitor()
    @ObservationIgnored private var knownUIDs: Set<String> = []
    @ObservationIgnored private var appearedAt: [String: Date] = [:]
    @ObservationIgnored private var previousOutputUID: String?
    @ObservationIgnored private var previousInputUID: String?
    @ObservationIgnored private var inputHistory: [String] = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    /// Device churn right after a Core Audio restart is not a real plug-in.
    @ObservationIgnored private var suppressAutoSwitchUntil = Date.distantPast

    init() {
        config = Store.load()
    }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true
        refreshDevices()
        knownUIDs = Set(devices.filter(\.isSelectable).map(\.uid))

        outputEngine.onSampleRateChange = { [weak self] in
            Task { @MainActor in self?.restartOutput() }
        }
        micEngine.onStateChange = { [weak self] in
            Task { @MainActor in self?.micBoostRunning = self?.micEngine.isRunning ?? false }
        }
        micEngine.onError = { [weak self] msg in
            Task { @MainActor in self?.lastError = msg }
        }
        monitor.onDevicesChanged = { [weak self] in Task { @MainActor in self?.devicesChanged() } }
        monitor.onDefaultOutputChanged = { [weak self] in Task { @MainActor in self?.defaultOutputChanged() } }
        monitor.onDefaultInputChanged = { [weak self] in Task { @MainActor in self?.defaultInputChanged() } }
        monitor.onServiceRestarted = { [weak self] in Task { @MainActor in self?.audioServiceRestarted() } }
        monitor.start()

        if driverInstalled {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            micEngine.activate()
        }
        defaultOutputChanged()
        defaultInputChanged()
        // A previous run may have ended without shutdown() (killed, crashed) and left AudioEQ Mic as
        // the default input although the source no longer has gain: give the real mic back.
        if defaultInput?.uid == VirtualDeviceUID.mic, let src = micSource, micGain(for: src.uid) <= 0.05 {
            selectInput(src)
        }
        if let out = currentOutput { editingProfileID = config.profile(forDevice: out.outputKey).id }
    }

    func shutdown() {
        outputEngine.stop()
        // Without the app nothing feeds AudioEQ Mic: hand the real mic back to the system.
        if defaultInput?.uid == VirtualDeviceUID.mic, let src = micSource { CA.setDefaultDevice(src.id, input: true) }
        micEngine.deactivate()
        saveTask?.cancel()
        Store.save(config)
    }

    /// False in --snapshot mode: a second instance must never overwrite the running app's config.
    var persist = true

    private func scheduleSave() {
        guard persist else { return }
        saveTask?.cancel()
        let snapshot = config
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            Store.save(snapshot)
        }
    }

    // MARK: - Devices

    var outputDevices: [AudioDevice] { devices.filter { $0.isSelectable && $0.hasOutput } }
    var inputDevices: [AudioDevice] { devices.filter { $0.isSelectable && $0.hasInput } }

    /// Loads devices and defaults without starting any audio engine (used by --snapshot).
    func loadForSnapshot() {
        persist = false
        refreshDevices()
        currentOutput = AudioDevice(id: CA.defaultDevice(input: false))
        defaultInput = AudioDevice(id: CA.defaultDevice(input: true))
        micSource = config.lastInputSourceUID.flatMap { CA.device(forUID: $0) }.flatMap(AudioDevice.init(id:)) ?? defaultInput
        if let out = currentOutput { editingProfileID = config.profile(forDevice: out.outputKey).id }
    }

    /// Generic devices and profiles for README screenshots: nothing from this Mac is shown.
    func loadDemo() {
        persist = false
        let usb = AudioDevice(demoID: 901, uid: "demo.usb", name: "Écouteurs USB", transport: kAudioDeviceTransportTypeUSB, inputs: 1, outputs: 2)
        let speakers = AudioDevice(demoID: 902, uid: "demo.speakers", name: "Haut-parleurs MacBook Pro", transport: kAudioDeviceTransportTypeBuiltIn, inputs: 0, outputs: 2)
        let mic = AudioDevice(demoID: 903, uid: "demo.mic", name: "Micro MacBook Pro", transport: kAudioDeviceTransportTypeBuiltIn, inputs: 1, outputs: 0)
        let display = AudioDevice(demoID: 904, uid: "demo.display", name: "Écran externe", transport: kAudioDeviceTransportTypeHDMI, inputs: 0, outputs: 2)
        let iem = EQProfile(name: "Intras", preamp: -3.5, bands: [
            EQBand(type: .lowShelf, frequency: 105, gain: 2.5, q: 0.7),
            EQBand(frequency: 320, gain: 2, q: 1),
            EQBand(frequency: 2200, gain: -2.5, q: 1.6),
            EQBand(frequency: 5800, gain: 3, q: 3.5),
            EQBand(type: .highShelf, frequency: 10000, gain: -1.5, q: 0.7),
        ])
        var cfg = AppConfig()
        cfg.profiles.append(iem)
        let bass = cfg.profiles.first { $0.name.hasPrefix("Basses") }?.id
        cfg.devices = [
            "demo.usb": DeviceSettings(name: usb.name, profileID: iem.id, autoSwitchInput: true, micGainDB: 12, hasOutput: true, hasInput: true),
            "demo.speakers": DeviceSettings(name: speakers.name, hasOutput: true),
            "demo.display": DeviceSettings(name: display.name, autoSwitchOutput: false, hasOutput: true),
            "demo.mic": DeviceSettings(name: mic.name, hasOutput: false, hasInput: true),
            "demo.airpods:output": DeviceSettings(name: "AirPods Pro", profileID: bass, hasOutput: true),
            "demo.airpods:input": DeviceSettings(name: "AirPods Pro", autoSwitchInput: false, hasOutput: false, hasInput: true),
        ]
        cfg.lastInputSourceUID = usb.uid
        config = cfg
        devices = [usb, speakers, mic, display]
        currentOutput = usb
        defaultInput = usb
        micSource = usb
        driverInstalled = true
        driverUpdateAvailable = false
        outputRunning = true
        editingProfileID = iem.id
    }

    func recheckDriverVersion() {
        driverUpdateAvailable = DriverInstaller.updateAvailable
        log.info("Pilote : installé \(DriverInstaller.installedVersion ?? "aucun", privacy: .public), embarqué \(DriverInstaller.bundledVersion ?? "aucun", privacy: .public), maj \(self.driverUpdateAvailable, privacy: .public)")
    }

    private func refreshDevices() {
        devices = AudioDevice.all()
        let wasInstalled = driverInstalled
        driverInstalled = MicBoostEngine.isDriverInstalled
        recheckDriverVersion()
        if driverInstalled && !wasInstalled && started {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            micEngine.activate()
        }
        var cfg = config
        var changed = false
        for dev in devices where dev.isSelectable {
            if dev.hasOutput {
                let key = dev.outputKey
                if cfg.devices[key] == nil {
                    cfg.devices[key] = DeviceSettings(name: dev.outputDisplayName,
                                                      autoSwitchOutput: !dev.isVirtual,
                                                      autoSwitchInput: !dev.isVirtual && !dev.isBluetooth,
                                                      hasOutput: true, hasInput: dev.hasInput && key == dev.uid)
                    changed = true
                }
            }
            if dev.hasInput {
                if var s = cfg.devices[dev.inputKey] {
                    if !s.hasInput { s.hasInput = true; cfg.devices[dev.inputKey] = s; changed = true }
                } else {
                    cfg.devices[dev.inputKey] = DeviceSettings(name: dev.name, autoSwitchOutput: !dev.isVirtual,
                                                               autoSwitchInput: !dev.isVirtual && !dev.isBluetooth,
                                                               hasOutput: false, hasInput: true)
                    changed = true
                }
            }
        }
        if changed { config = cfg }
    }

    private func device(uid: String) -> AudioDevice? { devices.first { $0.uid == uid } }

    private func recentlyAppeared(_ uid: String) -> Bool {
        guard let date = appearedAt[uid] else { return false }
        return Date().timeIntervalSince(date) < 6
    }

    private func devicesChanged() {
        let old = knownUIDs
        refreshDevices()
        let selectable = devices.filter(\.isSelectable)
        knownUIDs = Set(selectable.map(\.uid))
        let newUIDs = Set(DeviceDiff.newlyAppeared(previous: old, current: selectable.map(\.uid)))
        let newOnes = selectable.filter { newUIDs.contains($0.uid) }
        let now = Date()
        for d in newOnes { appearedAt[d.uid] = now }
        if !newOnes.isEmpty { log.notice("Nouveaux appareils : \(newOnes.map(\.name).joined(separator: ", "), privacy: .public)") }

        if config.autoSwitchEnabled, !driverBusy, Date() >= suppressAutoSwitchUntil {
            if let out = newOnes.last(where: { $0.hasOutput && (config.devices[$0.outputKey]?.autoSwitchOutput ?? true) }) {
                CA.setDefaultDevice(out.id, input: false)
            }
            if let inp = newOnes.last(where: { $0.hasInput && (config.devices[$0.inputKey]?.autoSwitchInput ?? true) }) {
                selectInput(inp)
            }
        }

        // The mic feeding AudioEQ Mic went away: pick another one.
        if let src = micSource, !knownUIDs.contains(src.uid) {
            micSource = nil
            if defaultInput?.uid == VirtualDeviceUID.mic, let fallback = fallbackInput() {
                selectInput(fallback)
            }
        }
        defaultOutputChanged()
        defaultInputChanged()
    }

    private func fallbackInput() -> AudioDevice? {
        let inputs = inputDevices
        for uid in inputHistory.reversed() { if let d = inputs.first(where: { $0.uid == uid }) { return d } }
        return inputs.first { $0.transportType == kAudioDeviceTransportTypeBuiltIn } ?? inputs.first
    }

    // MARK: - Output

    private func defaultOutputChanged() {
        let id = CA.defaultDevice(input: false)
        guard let dev = AudioDevice(id: id), !dev.isAggregate, !dev.isOurs else { return }

        // macOS switched on its own to a device the user excluded from auto-switching: undo it.
        if dev.uid != previousOutputUID, config.autoSwitchEnabled, recentlyAppeared(dev.uid),
           config.devices[dev.outputKey]?.autoSwitchOutput == false,
           let prevUID = previousOutputUID, let prev = AudioDevice(id: CA.device(forUID: prevUID) ?? 0) {
            appearedAt[dev.uid] = nil
            CA.setDefaultDevice(prev.id, input: false)
            return
        }
        previousOutputUID = dev.uid
        let changed = currentOutput?.outputKey != dev.outputKey || currentOutput?.id != dev.id
        currentOutput = dev
        if changed {
            monitor.watchDataSource(of: dev.id)
            editingProfileID = config.profile(forDevice: dev.outputKey).id
        }
        applyOutput()
    }

    func applyOutput() {
        guard let out = currentOutput, config.eqEnabled else {
            outputEngine.stop()
            outputRunning = false
            return
        }
        let profile = config.profile(forDevice: out.outputKey)
        if outputEngine.isRunning, outputEngine.deviceUID == out.uid {
            outputEngine.update(profile: profile)
        } else {
            do {
                try outputEngine.start(deviceUID: out.uid, profile: profile)
                lastError = nil
                log.notice("EQ sortie démarré sur \(out.uid, privacy: .public) à \(self.outputEngine.sampleRate) Hz, profil \(profile.name, privacy: .public)")
            } catch {
                lastError = "EQ sortie : \(error)"
                log.error("EQ sortie échec : \(String(describing: error), privacy: .public)")
            }
        }
        outputRunning = outputEngine.isRunning
    }

    private func restartOutput() {
        outputEngine.stop()
        applyOutput()
    }

    func selectOutput(_ dev: AudioDevice) { CA.setDefaultDevice(dev.id, input: false) }

    // MARK: - Input

    private func defaultInputChanged() {
        let id = CA.defaultDevice(input: true)
        guard let dev = AudioDevice(id: id) else { return }
        defaultInput = dev

        if dev.uid == VirtualDeviceUID.mic {
            if micSource == nil {
                micSource = config.lastInputSourceUID.flatMap(device(uid:)) ?? fallbackInput()
            }
            configureMic()
            return
        }
        guard dev.isSelectable, dev.hasInput else { return }

        if dev.uid != previousInputUID, config.autoSwitchEnabled, recentlyAppeared(dev.uid),
           config.devices[dev.inputKey]?.autoSwitchInput == false,
           let prevUID = previousInputUID, let prev = device(uid: prevUID) {
            appearedAt[dev.uid] = nil
            selectInput(prev)
            return
        }
        selectInput(dev)
    }

    /// Makes `dev` the active microphone, through AudioEQ Mic when it has gain.
    func selectInput(_ dev: AudioDevice) {
        log.notice("Entrée : \(dev.name, privacy: .public), gain \(self.micGain(for: dev.uid)) dB")
        previousInputUID = dev.uid
        micSource = dev
        inputHistory.removeAll { $0 == dev.uid }
        inputHistory.append(dev.uid)
        if config.lastInputSourceUID != dev.uid { config.lastInputSourceUID = dev.uid }

        let wantVirtual = driverInstalled && micGain(for: dev.uid) > 0.05
        let target: AudioObjectID? = wantVirtual ? CA.device(forUID: VirtualDeviceUID.mic) : dev.id
        if let target, CA.defaultDevice(input: true) != target { CA.setDefaultDevice(target, input: true) }
        configureMic()
    }

    private func configureMic() {
        guard driverInstalled else { return }
        micEngine.configure(sourceUID: micSource?.uid, gainDB: micSource.map { micGain(for: $0.uid) } ?? 0)
    }

    func micGain(for uid: String) -> Double { config.devices[uid]?.micGainDB ?? 0 }

    func setMicGain(_ db: Double, for uid: String) {
        let old = micGain(for: uid)
        config.devices[uid, default: DeviceSettings(name: uid, hasOutput: false, hasInput: true)].micGainDB = db
        guard let src = micSource, src.uid == uid else { return }
        let crossed = (old > 0.05) != (db > 0.05)
        if crossed { selectInput(src) } else { configureMic() }
    }

    // MARK: - Profiles

    var currentProfile: EQProfile {
        currentOutput.map { config.profile(forDevice: $0.outputKey) } ?? .flat
    }

    func assignProfile(_ id: UUID, toOutputKey key: String) {
        config.devices[key]?.profileID = id
        if key == currentOutput?.outputKey { applyOutput() }
    }

    func updateProfile(_ profile: EQProfile) {
        guard let i = config.profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        config.profiles[i] = profile
        if currentProfile.id == profile.id { applyOutput() }
    }

    @discardableResult
    func addProfile(_ profile: EQProfile) -> EQProfile {
        config.profiles.append(profile)
        editingProfileID = profile.id
        return profile
    }

    func deleteProfile(_ id: UUID) {
        guard id != EQProfile.flatID else { return }
        config.profiles.removeAll { $0.id == id }
        for key in config.devices.keys where config.devices[key]?.profileID == id { config.devices[key]?.profileID = nil }
        if config.defaultProfileID == id { config.defaultProfileID = EQProfile.flatID }
        if editingProfileID == id { editingProfileID = currentProfile.id }
        applyOutput()
    }

    func setEQEnabled(_ on: Bool) {
        config.eqEnabled = on
        applyOutput()
    }

    // MARK: - Driver

    func installDriver() { runDriverAction(install: true) }

    func uninstallDriver() {
        // Give the real mic back before the virtual one disappears.
        if defaultInput?.uid == VirtualDeviceUID.mic, let src = micSource { CA.setDefaultDevice(src.id, input: true) }
        runDriverAction(install: false)
    }

    private func runDriverAction(install: Bool) {
        guard !driverBusy else { return }
        driverBusy = true
        suppressAutoSwitchUntil = Date().addingTimeInterval(8)
        Task {
            do {
                if install { try await DriverInstaller.install() } else { try await DriverInstaller.uninstall() }
                lastError = nil
                log.notice("Pilote \(install ? "installé" : "désinstallé", privacy: .public)")
            } catch DriverInstaller.Failure.cancelled {
                // User dismissed the password dialog: nothing to report.
            } catch {
                lastError = "Pilote : \(error.localizedDescription)"
            }
            // coreaudiod restarts; the restart notification reloads everything, this is a fallback.
            try? await Task.sleep(for: .seconds(3))
            audioServiceRestarted()
            driverBusy = false
        }
    }

    /// coreaudiod restarted: every aggregate, tap and listener on devices is gone.
    private func audioServiceRestarted() {
        log.notice("Core Audio a redémarré, rechargement")
        suppressAutoSwitchUntil = max(suppressAutoSwitchUntil, Date().addingTimeInterval(4))
        outputEngine.stop()
        micEngine.deactivate()
        currentOutput = nil
        refreshDevices()
        knownUIDs = Set(devices.filter(\.isSelectable).map(\.uid))
        if driverInstalled { micEngine.activate() }
        defaultOutputChanged()
        defaultInputChanged()
    }

    // MARK: - Launch at login

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                lastError = "Lancement au démarrage : \(error.localizedDescription)"
            }
        }
    }
}
