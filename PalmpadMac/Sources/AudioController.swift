import AudioToolbox
import CoreAudio
import Foundation
import PalmpadKit

/// The Mac's output volume, mute and output device, through CoreAudio (public API).
///
/// CoreAudio is a C API: every query names a property by selector, scope and element, and
/// passes a pointer for the result. `get`/`set` below wrap that pattern. Listeners report
/// changes made on the Mac too (volume keys, Control Centre, plugging in headphones).
///
/// Callbacks and state live on `queue` (the server queue).
final class AudioController {
    var onChange: ((AudioState) -> Void)?

    private let queue: DispatchQueue
    private var listening = false
    private var watchedDevice: AudioObjectID = kAudioObjectUnknown
    private var last: AudioState?
    private var volumeCheck: DispatchWorkItem?
    private lazy var systemListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.refresh() }
    private lazy var deviceListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.refresh() }

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    var state: AudioState { readState() }

    /// The system-wide changes to follow: which output is the default, and which exist.
    private static let systemSelectors = [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices]

    func start() {
        guard !listening else { return }
        listening = true
        for selector in Self.systemSelectors {
            var address = Self.address(selector, scope: kAudioObjectPropertyScopeGlobal)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, systemListener)
        }
        last = nil
        refresh()
    }

    func stop() {
        guard listening else { return }
        listening = false
        for selector in Self.systemSelectors {
            var address = Self.address(selector, scope: kAudioObjectPropertyScopeGlobal)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, systemListener)
        }
        watch(kAudioObjectUnknown)
    }

    func perform(_ command: AudioCommand) {
        let device = Self.defaultOutput()
        switch command {
        case .setVolume(let volume):
            setVolumeShowingHUD(volume, on: device)
        case .stepVolume(let up):
            // Exactly what the Mac's own volume keys do: a sixteenth, unmuting, with the HUD.
            MediaKeys.press(up ? .soundUp : .soundDown)
        case .setMuted(let muted):
            let current: UInt32? = Self.get(kAudioDevicePropertyMute, on: device)
            if let current {
                if (current == 1) != muted { MediaKeys.press(.mute) }
            } else {
                Self.set(UInt32(muted ? 1 : 0), kAudioDevicePropertyMute, on: device)
            }
        case .selectOutput(let uid):
            guard let target = Self.outputDevices().first(where: { Self.uid(of: $0) == uid }) else { return }
            var id = target
            for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice] {
                var address = Self.address(selector, scope: kAudioObjectPropertyScopeGlobal)
                AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                           UInt32(MemoryLayout<AudioObjectID>.size), &id)
            }
        }
        refresh()
    }

    /// Sets an exact level and still shows the Mac's volume HUD, which only the volume keys
    /// bring up: the level is set one quarter step short of the target, and a Shift-Option
    /// volume key takes the last step. The key is handled by another process a moment later,
    /// so a check after the drag settles puts the exact level back if the key landed elsewhere.
    private func setVolumeShowingHUD(_ target: Double, on device: AudioObjectID) {
        let target = min(max(target, 0), 1)
        guard let current = Self.volume(of: device) else { return setVolume(target, on: device) }
        let muted: UInt32? = Self.get(kAudioDevicePropertyMute, on: device)
        guard abs(target - current) > 0.001 || muted == 1 else { return }
        let up = target > current || (target == current && target > 0)
        let step = 1.0 / 64
        setVolume(up ? max(target - step, 0) : min(target + step, 1), on: device)
        MediaKeys.press(up ? .soundUp : .soundDown, fine: true)

        volumeCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in
            guard let self, let now = Self.volume(of: device) else { return }
            if abs(now - target) > step / 2 {
                NSLog("Volume key landed at \(now), wanted \(target); setting it directly")
                self.setVolume(target, on: device)
                self.refresh()
            }
        }
        volumeCheck = check
        queue.asyncAfter(deadline: .now() + 0.3, execute: check)
    }

    private func setVolume(_ volume: Double, on device: AudioObjectID) {
        let clamped = Float32(min(max(volume, 0), 1))
        Self.set(clamped, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, on: device)
        // Turning the volume up unmutes, as the Mac's own keys do.
        if clamped > 0 { Self.set(UInt32(0), kAudioDevicePropertyMute, on: device) }
    }

    // MARK: State

    private func refresh() {
        let device = Self.defaultOutput()
        if device != watchedDevice { watch(device) }
        let state = readState()
        guard state != last else { return }
        last = state
        onChange?(state)
    }

    /// Follows volume and mute on the current output device only.
    private func watch(_ device: AudioObjectID) {
        let selectors = [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute]
        if watchedDevice != kAudioObjectUnknown {
            for selector in selectors {
                var address = Self.address(selector)
                AudioObjectRemovePropertyListenerBlock(watchedDevice, &address, queue, deviceListener)
            }
        }
        watchedDevice = device
        guard device != kAudioObjectUnknown else { return }
        for selector in selectors {
            var address = Self.address(selector)
            AudioObjectAddPropertyListenerBlock(device, &address, queue, deviceListener)
        }
    }

    private func readState() -> AudioState {
        let device = Self.defaultOutput()
        let outputs = Self.outputDevices().compactMap { id -> AudioOutput? in
            guard let uid = Self.uid(of: id) else { return nil }
            let name = Self.name(of: id) ?? "Output"
            return AudioOutput(id: uid, name: name, kind: Self.kind(of: id, name: name))
        }
        let muted: UInt32? = Self.get(kAudioDevicePropertyMute, on: device)
        return AudioState(volume: Self.volume(of: device), muted: muted == 1,
                          outputs: outputs, currentOutputID: Self.uid(of: device))
    }

    // MARK: CoreAudio helpers

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func get<T>(_ selector: AudioObjectPropertySelector, on object: AudioObjectID,
                               scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) -> T? {
        guard object != kAudioObjectUnknown else { return nil }
        var address = address(selector, scope: scope)
        guard AudioObjectHasProperty(object, &address) else { return nil }
        var size = UInt32(MemoryLayout<T>.size)
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer) == noErr else { return nil }
        return pointer.pointee
    }

    @discardableResult
    private static func set<T>(_ value: T, _ selector: AudioObjectPropertySelector, on object: AudioObjectID) -> Bool {
        guard object != kAudioObjectUnknown else { return false }
        var address = address(selector)
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(object, &address),
              AudioObjectIsPropertySettable(object, &address, &settable) == noErr, settable.boolValue else { return false }
        var value = value
        return AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value) == noErr
    }

    private static func defaultOutput() -> AudioObjectID {
        get(kAudioHardwarePropertyDefaultOutputDevice, on: AudioObjectID(kAudioObjectSystemObject),
            scope: kAudioObjectPropertyScopeGlobal) ?? kAudioObjectUnknown
    }

    private static func volume(of device: AudioObjectID) -> Double? {
        let value: Float32? = get(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, on: device)
        return value.map(Double.init)
    }

    private static func string(_ selector: AudioObjectPropertySelector, of device: AudioObjectID) -> String? {
        let value: Unmanaged<CFString>? = get(selector, on: device, scope: kAudioObjectPropertyScopeGlobal)
        return value?.takeRetainedValue() as String?
    }

    private static func uid(of device: AudioObjectID) -> String? { string(kAudioDevicePropertyDeviceUID, of: device) }
    private static func name(of device: AudioObjectID) -> String? { string(kAudioObjectPropertyName, of: device) }

    /// Devices with at least one output stream, skipping the system's hidden aggregates.
    private static func outputDevices() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = address(kAudioHardwarePropertyDevices, scope: kAudioObjectPropertyScopeGlobal)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { id in
            var streams = Self.address(kAudioDevicePropertyStreams)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0 else { return false }
            let transport: UInt32? = get(kAudioDevicePropertyTransportType, on: id, scope: kAudioObjectPropertyScopeGlobal)
            return transport != kAudioDeviceTransportTypeAggregate
        }
    }

    private static func kind(of device: AudioObjectID, name: String) -> AudioOutput.Kind {
        let transport: UInt32? = get(kAudioDevicePropertyTransportType, on: device, scope: kAudioObjectPropertyScopeGlobal)
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn:
            return name.localizedCaseInsensitiveContains("headphone") ? .headphones : .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return .bluetooth
        case kAudioDeviceTransportTypeAirPlay:
            return .airPlay
        case kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeHDMI:
            return .display
        case kAudioDeviceTransportTypeUSB:
            return .usb
        default:
            return .other
        }
    }
}
