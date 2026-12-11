import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Microphone order setting")
struct MicrophoneOrderSettingTests {
    nonisolated private static let builtIn = AudioInputDevice(uid: "built-in", name: "MacBook Pro Microphone", isDefault: true)
    nonisolated private static let usb = AudioInputDevice(uid: "usb", name: "Shure MV7", isDefault: false)

    private func makeModel(_ defaults: UserDefaults = temporaryDefaults()) -> AppModel {
        AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("mic-order"))
    }

    private func countingLookup(_ devices: [AudioInputDevice]) -> (lookup: @Sendable () -> [AudioInputDevice], calls: OSAllocatedUnfairLock<Int>) {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        return ({ calls.withLock { $0 += 1 }; return devices }, calls)
    }

    private func uids(_ model: AppModel) -> [String] {
        model.settings.inputDeviceOrder.map(\.uid)
    }

    @Test("a saved single microphone becomes a one-item list")
    func migratesSingleChoice() {
        let defaults = temporaryDefaults()
        defaults.set("usb", forKey: "inputDeviceUID")
        let model = makeModel(defaults)
        #expect(model.settings.inputDeviceOrder == [PreferredMicrophone(uid: "usb", name: "")])
        #expect(defaults.data(forKey: "inputDeviceOrder") != nil)
    }

    @Test("with no list a take asks CoreAudio nothing and records from the system default")
    func emptyListIsSystemDefault() async {
        let model = makeModel()
        let (lookup, calls) = countingLookup([Self.builtIn, Self.usb])
        model.inputDevicesLookup = lookup
        let uid = await model.takeInputDeviceUID()
        #expect(uid == nil)
        #expect(calls.withLock { $0 } == 0)
    }

    @Test("one microphone is opened as before, connected or not, without a device scan")
    func singleChoiceSkipsTheScan() async {
        let model = makeModel()
        let (lookup, calls) = countingLookup([Self.builtIn])
        model.inputDevicesLookup = lookup
        model.inputDeviceUID = "usb"
        let uid = await model.takeInputDeviceUID()
        #expect(uid == "usb")
        #expect(calls.withLock { $0 } == 0)
    }

    @Test("a take records from the first connected microphone in the order", arguments: [
        ([builtIn, usb], "usb"),
        ([builtIn], "built-in"),
        ([AudioInputDevice(uid: "other", name: "Other", isDefault: true)], nil),
    ] as [([AudioInputDevice], String?)])
    func firstConnected(_ connected: [AudioInputDevice], _ expected: String?) async {
        let model = makeModel()
        model.settings.inputDeviceOrder = [
            PreferredMicrophone(uid: "gone", name: "Old Mic"),
            PreferredMicrophone(uid: "usb", name: "Shure MV7"),
            PreferredMicrophone(uid: "built-in", name: "MacBook Pro Microphone"),
        ]
        model.inputDevicesLookup = { connected }
        let uid = await model.takeInputDeviceUID()
        #expect(uid == expected)
    }

    @Test("picking a microphone puts it first and keeps the rest; System Default empties the list")
    func pickMovesToTop() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        model.chooseInputDevice(uid: "a", name: "A")
        model.chooseInputDevice(uid: "b", name: "B")
        model.chooseInputDevice(uid: "c", name: "C")
        #expect(uids(model) == ["c", "b", "a"])
        model.chooseInputDevice(uid: "a", name: nil)
        #expect(uids(model) == ["a", "c", "b"])
        #expect(model.settings.inputDeviceOrder.first?.name == "A", "a pick without a name keeps the one remembered")
        #expect(defaults.string(forKey: "inputDeviceUID") == "a", "older builds read the first choice")
        model.chooseInputDevice(uid: "", name: nil)
        #expect(model.settings.inputDeviceOrder.isEmpty)
        #expect(defaults.string(forKey: "inputDeviceUID") == "")
    }

    @Test("the list is added to at the end, moved one step and pruned")
    func editsTheList() {
        let model = makeModel()
        model.addInputDevice(Self.builtIn)
        model.addInputDevice(Self.usb)
        model.addInputDevice(Self.usb)
        #expect(uids(model) == ["built-in", "usb"])
        model.moveInputDevice("usb", by: -1)
        #expect(uids(model) == ["usb", "built-in"])
        model.moveInputDevice("usb", by: -1)
        #expect(uids(model) == ["usb", "built-in"], "the first stays first")
        model.moveInputDevice("usb", by: 1)
        #expect(uids(model) == ["built-in", "usb"])
        model.removeInputDevice("built-in")
        #expect(uids(model) == ["usb"])
        #expect(model.inputDeviceUID == "usb")
    }

    @Test("a first choice an older build saved goes to the top on the next read; its System Default empties the list")
    func reconcilesOlderBuildsChoice() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        model.addInputDevice(Self.builtIn)
        model.addInputDevice(Self.usb)

        defaults.set("usb", forKey: "inputDeviceUID")
        model.reloadSettings()
        #expect(model.settings.inputDeviceOrder == [
            PreferredMicrophone(uid: "usb", name: "Shure MV7"),
            PreferredMicrophone(uid: "built-in", name: "MacBook Pro Microphone"),
        ])

        defaults.set("", forKey: "inputDeviceUID")
        model.reloadSettings()
        #expect(model.settings.inputDeviceOrder.isEmpty)
    }

    @Test("a remembered microphone takes the name CoreAudio gives it now")
    func refreshesNames() {
        let model = makeModel()
        model.inputDeviceUID = "usb"
        model.rememberInputNames(from: [Self.builtIn, Self.usb])
        #expect(model.settings.inputDeviceOrder == [PreferredMicrophone(uid: "usb", name: "Shure MV7")])
    }

    @Test("the menus check the microphone a take would use")
    func checkedInput() {
        let model = makeModel()
        #expect(model.checkedInputUID(among: [Self.builtIn, Self.usb]) == "")
        model.settings.inputDeviceOrder = [PreferredMicrophone(uid: "gone", name: "Old"), PreferredMicrophone(uid: "usb", name: "Shure MV7")]
        #expect(model.checkedInputUID(among: [Self.builtIn, Self.usb]) == "usb")
        #expect(model.checkedInputUID(among: [Self.builtIn]) == "")
    }
}
