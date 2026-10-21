import AudioToolbox
import CoreAudio
import Foundation
import ParolaCore
import os

/// Tells the reader that the output it plays to has gone: the system default output changed, or the device
/// the reading is bound to stopped. `start(boundDevice:)` replaces any earlier watch; `onChange` runs on
/// the main actor.
@MainActor
public protocol OutputDeviceMonitoring: AnyObject {
    var onChange: (@MainActor () -> Void)? { get set }

    func start(boundDevice: AudioDeviceID?)

    func stop()
}

#if os(macOS)
@MainActor
public final class OutputDeviceMonitor: OutputDeviceMonitoring {
    public var onChange: (@MainActor () -> Void)?

    private var boundDevice: AudioDeviceID?
    private var listeners: [PropertyListener] = []
    private var watch = 0

    public init() {}

    public func start(boundDevice: AudioDeviceID?) {
        stop()
        self.boundDevice = boundDevice
        let watch = self.watch
        listeners.append(PropertyListener(
            object: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDefaultOutputDevice
        ) { @Sendable [weak self] in
            Task { @MainActor in self?.defaultOutputChanged(watch: watch) }
        })
        if let boundDevice {
            listeners.append(PropertyListener(object: boundDevice, selector: kAudioDevicePropertyDeviceIsAlive) {
                @Sendable [weak self] in
                Task { @MainActor in self?.boundDeviceChanged(watch: watch) }
            })
        }
    }

    public func stop() {
        watch += 1
        listeners.removeAll()
        boundDevice = nil
    }

    private func defaultOutputChanged(watch: Int) {
        guard watch == self.watch else { return }
        if let boundDevice, OutputDevices.defaultOutput() == boundDevice { return }
        onChange?()
    }

    private func boundDeviceChanged(watch: Int) {
        guard watch == self.watch, let boundDevice, !OutputDevices.isAlive(boundDevice) else { return }
        onChange?()
    }
}

private final class PropertyListener {
    private let remove: @Sendable () -> Void

    init(object: AudioObjectID, selector: AudioObjectPropertySelector, onChange: @escaping @Sendable () -> Void) {
        remove = PropertyListeners.add(object: object, selector: selector, onChange)
    }

    deinit {
        remove()
    }
}

/// Core Audio never removes a Swift block listener, so listeners are C functions that get a token, not a pointer.
private enum PropertyListeners {
    private struct Registry {
        var next: UInt = 1
        var live: [UInt: @Sendable () -> Void] = [:]
    }

    private static let registry = OSAllocatedUnfairLock(initialState: Registry())

    static func add(
        object: AudioObjectID, selector: AudioObjectPropertySelector, _ notify: @escaping @Sendable () -> Void
    ) -> @Sendable () -> Void {
        let token = registry.withLock { registry -> UInt in
            defer { registry.next += 1 }
            registry.live[registry.next] = notify
            return registry.next
        }
        var added = propertyAddress(selector)
        let status = AudioObjectAddPropertyListener(object, &added, propertyChanged, UnsafeMutableRawPointer(bitPattern: token))
        guard status == noErr else {
            ParolaLog.error(.readAloud, "could not watch the audio output for changes")
            _ = registry.withLock { $0.live.removeValue(forKey: token) }
            return {}
        }
        return {
            guard registry.withLock({ $0.live.removeValue(forKey: token) }) != nil else { return }
            var removed = propertyAddress(selector)
            AudioObjectRemovePropertyListener(object, &removed, propertyChanged, UnsafeMutableRawPointer(bitPattern: token))
        }
    }

    /// A delivery already handed to the main queue is dropped there if the listener was removed meanwhile.
    static func deliver(token: UInt) {
        guard registry.withLock({ $0.live[token] }) != nil else { return }
        DispatchQueue.main.async {
            registry.withLock { $0.live[token] }?()
        }
    }

    private static func propertyAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}

private func propertyChanged(
    _: AudioObjectID, _: UInt32, _: UnsafePointer<AudioObjectPropertyAddress>, context: UnsafeMutableRawPointer?
) -> OSStatus {
    PropertyListeners.deliver(token: UInt(bitPattern: context))
    return noErr
}

enum OutputDevices {
    static func defaultOutput() -> AudioDeviceID? {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    static func isAlive(_ device: AudioDeviceID) -> Bool {
        var alive = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &alive) == noErr && alive != 0
    }

    static func current(of unit: AudioUnit) -> AudioDeviceID? {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, &size)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    static func bind(_ unit: AudioUnit, to device: AudioDeviceID) -> OSStatus {
        var device = device
        return AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &device,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
    }
}
#endif
