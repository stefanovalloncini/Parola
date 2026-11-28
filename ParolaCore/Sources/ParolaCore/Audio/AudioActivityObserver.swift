#if os(macOS)
import Foundation
import CoreAudio
import os

/// Calls back when what Core Audio says about who records and who plays may have changed: the process and device lists, each process's input and output flags, and each device's running flag. Nothing polls.
public enum AudioActivityObserver {
    struct Listener: Hashable, Sendable {
        var object: AudioObjectID
        var selector: AudioObjectPropertySelector
    }

    /// The Core Audio calls, so a test can see them made.
    struct Hardware: Sendable {
        var processObjects: @Sendable () -> [AudioObjectID]
        var deviceObjects: @Sendable () -> [AudioObjectID]
        var add: @Sendable (_ listener: Listener, _ token: UInt) -> OSStatus
        var remove: @Sendable (_ listener: Listener, _ token: UInt) -> OSStatus

        static let live = Hardware(
            processObjects: { AudioProcessObjectList.current() },
            deviceObjects: { AudioDevices.systemDeviceIDs() },
            add: { listener, token in
                var address = Self.address(listener.selector)
                return AudioObjectAddPropertyListener(
                    listener.object, &address, activityChanged, UnsafeMutableRawPointer(bitPattern: token)
                )
            },
            remove: { listener, token in
                var address = Self.address(listener.selector)
                return AudioObjectRemovePropertyListener(
                    listener.object, &address, activityChanged, UnsafeMutableRawPointer(bitPattern: token)
                )
            }
        )

        private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(
                mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
            )
        }
    }

    private struct State {
        var stopped = false
        var scheduled = false
        var listeners: [Listener: UInt] = [:]
    }

    private final class Session: Sendable {
        let queue: DispatchQueue
        let hardware: Hardware
        let interval: DispatchTimeInterval
        let notify: @Sendable () -> Void
        let state = OSAllocatedUnfairLock(initialState: State())

        init(queue: DispatchQueue, hardware: Hardware, interval: DispatchTimeInterval, notify: @escaping @Sendable () -> Void) {
            self.queue = queue
            self.hardware = hardware
            self.interval = interval
            self.notify = notify
        }

        var isStopped: Bool { state.withLock { $0.stopped } }

        /// On the queue: puts a listener on every object that should have one, and takes it off the ones that should not.
        func resync() {
            var wanted: Set<Listener> = [
                Listener(object: AudioObjectID(kAudioObjectSystemObject), selector: kAudioHardwarePropertyProcessObjectList),
                Listener(object: AudioObjectID(kAudioObjectSystemObject), selector: kAudioHardwarePropertyDevices),
            ]
            for object in hardware.processObjects() {
                wanted.insert(Listener(object: object, selector: kAudioProcessPropertyIsRunningInput))
                wanted.insert(Listener(object: object, selector: kAudioProcessPropertyIsRunningOutput))
            }
            for object in hardware.deviceObjects() {
                wanted.insert(Listener(object: object, selector: kAudioDevicePropertyDeviceIsRunningSomewhere))
            }
            let held = state.withLock { Set($0.listeners.keys) }
            for listener in held.subtracting(wanted) { release(listener) }
            for listener in wanted.subtracting(held) {
                guard !isStopped else { return }
                attach(listener)
            }
        }

        private func attach(_ listener: Listener) {
            let token = AudioActivityObserver.registry.withLock { registry -> UInt in
                defer { registry.next += 1 }
                registry.live[registry.next] = self
                return registry.next
            }
            let status = hardware.add(listener, token)
            guard status == noErr else {
                _ = AudioActivityObserver.registry.withLock { $0.live.removeValue(forKey: token) }
                if listener.object == AudioObjectID(kAudioObjectSystemObject) {
                    let failure = NSError(domain: NSOSStatusErrorDomain, code: Int(status))
                    ParolaLog.error(.audioCapture, "could not listen for audio activity", [.error: .error(failure)])
                }
                return
            }
            state.withLock { $0.listeners[listener] = token }
        }

        /// A vanished object may refuse the removal; the token goes either way.
        private func release(_ listener: Listener) {
            guard let token = state.withLock({ $0.listeners.removeValue(forKey: listener) }) else { return }
            _ = AudioActivityObserver.registry.withLock { $0.live.removeValue(forKey: token) }
            _ = hardware.remove(listener, token)
        }

        func releaseAll() {
            let held = state.withLock { Array($0.listeners.keys) }
            for listener in held { release(listener) }
        }

        /// From any thread: one delivery follows a burst of them, a moment after the first.
        func signal() {
            let schedules = state.withLock { state -> Bool in
                guard !state.stopped, !state.scheduled else { return false }
                state.scheduled = true
                return true
            }
            guard schedules else { return }
            queue.asyncAfter(deadline: .now() + interval) { [self] in deliver() }
        }

        private func deliver() {
            state.withLock { $0.scheduled = false }
            guard !isStopped else { return }
            resync()
            guard !isStopped else { return }
            notify()
        }
    }

    private struct Registry {
        var next: UInt = 1
        var live: [UInt: Session] = [:]
    }

    // The HAL gets a token, not a pointer, so a callback still in flight when its listener is removed finds nothing instead of freed memory.
    private static let registry = OSAllocatedUnfairLock(initialState: Registry())

    /// Calls `notify` on `queue`, once soon after this and then after each burst of changes, until the returned closure is called; none starts after it. Every Core Audio call it makes runs on `queue`.
    public static func observe(on queue: DispatchQueue, _ notify: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        observe(on: queue, hardware: .live, interval: .milliseconds(150), notify)
    }

    static func observe(
        on queue: DispatchQueue, hardware: Hardware, interval: DispatchTimeInterval, _ notify: @escaping @Sendable () -> Void
    ) -> @Sendable () -> Void {
        let session = Session(queue: queue, hardware: hardware, interval: interval, notify: notify)
        queue.async {
            guard !session.isStopped else { return }
            session.resync()
            guard !session.isStopped else { return }
            notify()
        }
        return {
            let first = session.state.withLock { state -> Bool in
                defer { state.stopped = true }
                return !state.stopped
            }
            guard first else { return }
            queue.async { session.releaseAll() }
        }
    }

    /// A delivery already handed to its queue is dropped there if the observer was stopped meanwhile.
    static func deliver(token: UInt) {
        registry.withLock { $0.live[token] }?.signal()
    }
}

private func activityChanged(
    _: AudioObjectID, _: UInt32, _: UnsafePointer<AudioObjectPropertyAddress>, context: UnsafeMutableRawPointer?
) -> OSStatus {
    AudioActivityObserver.deliver(token: UInt(bitPattern: context))
    return noErr
}

#endif
