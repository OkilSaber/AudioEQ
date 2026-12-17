import CoreAudio
import Foundation

/// Listens to the HAL for device list / default device / data source changes. Callbacks run on main.
final class DeviceMonitor {
    var onDevicesChanged: (() -> Void)?
    var onDefaultOutputChanged: (() -> Void)?
    var onDefaultInputChanged: (() -> Void)?
    var onServiceRestarted: (() -> Void)?

    private var systemListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var dataSourceListener: (AudioObjectID, AudioObjectPropertyListenerBlock)?

    func start() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let pairs: [(AudioObjectPropertySelector, () -> Void)] = [
            (kAudioHardwarePropertyDevices, { [weak self] in self?.onDevicesChanged?() }),
            (kAudioHardwarePropertyDefaultOutputDevice, { [weak self] in self?.onDefaultOutputChanged?() }),
            (kAudioHardwarePropertyDefaultInputDevice, { [weak self] in self?.onDefaultInputChanged?() }),
            (kAudioHardwarePropertyServiceRestarted, { [weak self] in self?.onServiceRestarted?() }),
        ]
        for (selector, action) in pairs {
            var addr = CA.address(selector)
            let block: AudioObjectPropertyListenerBlock = { _, _ in action() }
            if AudioObjectAddPropertyListenerBlock(system, &addr, .main, block) == noErr {
                systemListeners.append((addr, block))
            }
        }
    }

    /// Watches the output data source of the current output (headphone jack on Macs that switch sources).
    func watchDataSource(of device: AudioObjectID?) {
        if let (dev, block) = dataSourceListener {
            var addr = CA.address(kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput)
            AudioObjectRemovePropertyListenerBlock(dev, &addr, .main, block)
            dataSourceListener = nil
        }
        guard let device else { return }
        var addr = CA.address(kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput)
        guard AudioObjectHasProperty(device, &addr) else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.onDefaultOutputChanged?() }
        if AudioObjectAddPropertyListenerBlock(device, &addr, .main, block) == noErr {
            dataSourceListener = (device, block)
        }
    }

    deinit {
        let system = AudioObjectID(kAudioObjectSystemObject)
        for (addr, block) in systemListeners {
            var a = addr
            AudioObjectRemovePropertyListenerBlock(system, &a, .main, block)
        }
        watchDataSource(of: nil)
    }
}
