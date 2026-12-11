import Foundation
import ParolaCore

extension AppModel {
    /// Puts the microphone first, keeping the name it is remembered by when `name` is nil; an empty UID is System Default and empties the list.
    func chooseInputDevice(uid: String, name: String?) {
        guard !uid.isEmpty else {
            settings.inputDeviceOrder = []
            return
        }
        let known = settings.inputDeviceOrder.first { $0.uid == uid }?.name ?? ""
        settings.inputDeviceOrder = [PreferredMicrophone(uid: uid, name: name ?? known)] + settings.inputDeviceOrder.filter { $0.uid != uid }
    }

    func addInputDevice(_ device: AudioInputDevice) {
        guard !settings.inputDeviceOrder.contains(where: { $0.uid == device.uid }) else { return }
        settings.inputDeviceOrder.append(PreferredMicrophone(uid: device.uid, name: device.name))
    }

    /// Moves the microphone `offset` places, up for a negative one, stopping at either end.
    func moveInputDevice(_ uid: String, by offset: Int) {
        guard let from = settings.inputDeviceOrder.firstIndex(where: { $0.uid == uid }) else { return }
        let to = min(max(from + offset, 0), settings.inputDeviceOrder.count - 1)
        guard to != from else { return }
        var order = settings.inputDeviceOrder
        order.insert(order.remove(at: from), at: to)
        settings.inputDeviceOrder = order
    }

    func removeInputDevice(_ uid: String) {
        settings.inputDeviceOrder.removeAll { $0.uid == uid }
    }

    /// Each listed microphone that is connected takes the name CoreAudio gives it now.
    func rememberInputNames(from devices: [AudioInputDevice]) {
        let names = Dictionary(devices.map { ($0.uid, $0.name) }, uniquingKeysWith: { first, _ in first })
        let renamed = settings.inputDeviceOrder.map { mic in
            PreferredMicrophone(uid: mic.uid, name: names[mic.uid] ?? mic.name)
        }
        if renamed != settings.inputDeviceOrder { settings.inputDeviceOrder = renamed }
    }

    /// The input a take opens, nil for the system default; with one microphone or none CoreAudio is asked nothing, and a missing one falls to the default as before.
    func takeInputDeviceUID() async -> String? {
        let order = settings.inputDeviceOrder.map(\.uid)
        guard order.count > 1 else { return order.first }
        let lookup = inputDevicesLookup
        let connected = await Self.askCoreAudio { lookup() }
        return MicrophoneOrder.choice(order: order, connected: connected)
    }

    /// The row a microphone menu checks: the input a take would open among `devices`, or "" for System Default.
    func checkedInputUID(among devices: [AudioInputDevice]) -> String {
        MicrophoneOrder.choice(order: settings.inputDeviceOrder.map(\.uid), connected: devices) ?? ""
    }

    /// The saved list, with the first choice an older build saved put back on top, or emptied when that build chose System Default.
    nonisolated static func inputOrder(saved: [PreferredMicrophone], firstUID: String) -> [PreferredMicrophone] {
        guard !firstUID.isEmpty else { return [] }
        guard saved.first?.uid != firstUID else { return saved }
        let name = saved.first { $0.uid == firstUID }?.name ?? ""
        return [PreferredMicrophone(uid: firstUID, name: name)] + saved.filter { $0.uid != firstUID }
    }
}
