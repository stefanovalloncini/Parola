import AppKit
import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
@Suite("Take shortcuts")
struct TakeShortcutTests {
    private static let takeShortcuts: [SystemShortcut] = [.pauseRecording, .addMarker, .muteMicrophone]

    /// A take model that runs the take shortcuts' side effect, as a real launch does.
    private func makeModel(_ label: String) -> AppModel {
        let model = AppModel(bootstrap: AppBootstrap(
            mode: .test, library: makeTempLibraryURL(label), defaultsOverride: temporaryDefaults(),
            sideEffects: [.takeHotkeys], filePicker: TestFilePicker(), clock: ContinuousClock()
        ))
        model.settings.recordingCountInSeconds = 0
        model.freeDiskSpaceProvider = { 50_000_000_000 }
        model.cardMetadataOperation = { _ in nil }
        return model
    }

    private func bound(_ model: AppModel) -> [SystemShortcutController] {
        Self.takeShortcuts.map { shortcut in
            let controller = SystemShortcutController(shortcut)
            controller.monitorFactory = { _, _ in SilentHotkeyMonitor() }
            controller.bind(model)
            return controller
        }
    }

    @Test("they are off with no key until one is recorded")
    func offWithNoKey() {
        let model = makeRecordingModel("take-shortcuts-defaults")
        for shortcut in Self.takeShortcuts {
            let setting = shortcut.setting(in: model)
            #expect(!setting.enabled)
            #expect(setting.keyCode == SystemShortcut.noKey)
        }
        let stored = model.storedShortcuts(besides: nil).map(\.keyCode)
        #expect(!stored.contains(SystemShortcut.noKey), "no recorder clashes with a key nobody set")
        model.settings.muteHotkeyEnabled = true
        #expect(!model.systemWideShortcutEntries().map(\.label).contains("Mute or Unmute Microphone"), "switched on but with no key, it lists nothing")
        model.settings.muteHotkeyKeyCode = 46
        model.settings.muteHotkeyModifiers = Int(NSEvent.ModifierFlags([.control, .option]).rawValue)
        let entry = model.systemWideShortcutEntries().first { $0.label == "Mute or Unmute Microphone" }
        #expect(entry?.keys == "⌃⌥M")
    }

    @Test("they take their keys only while a take records or pauses, and give them back when it ends")
    func registeredOnlyDuringATake() async throws {
        let model = makeModel("take-shortcuts-register")
        let flags = Int(NSEvent.ModifierFlags([.control, .option]).rawValue)
        for (offset, shortcut) in Self.takeShortcuts.enumerated() {
            model.settings[keyPath: shortcut.enabledPath] = true
            model.settings[keyPath: shortcut.keyCodePath] = 35 + offset
            model.settings[keyPath: shortcut.modifiersPath] = flags
        }
        let controllers = bound(model)
        await settle()
        #expect(controllers.allSatisfy { $0.monitor == nil }, "with no take the keys pass through to other apps")

        try await startMeteredTake(model)
        let taken = await waitUntil { controllers.allSatisfy { $0.monitor != nil } }
        #expect(taken)
        #expect(model.pauseTake())
        await settle()
        #expect(controllers.allSatisfy { $0.monitor != nil }, "a paused take keeps them")

        await model.discardTake()
        let released = await waitUntil { controllers.allSatisfy { $0.monitor == nil } }
        #expect(released)
    }

    @Test("a take shortcut switched on with no key holds nothing, even during a take")
    func switchedOnWithoutAKeyHoldsNothing() async throws {
        let model = makeModel("take-shortcuts-no-key")
        model.settings.pauseHotkeyEnabled = true
        let controllers = bound(model)
        try await startMeteredTake(model)
        await settle()
        #expect(controllers[0].monitor == nil)
        await model.discardTake()
    }

    @Test("each does what its item in the Recording menu does, and nothing without a take")
    func actLikeTheirMenuItems() async throws {
        let model = makeRecordingModel("take-shortcuts-act")
        SystemShortcut.pauseRecording.perform(on: model)
        SystemShortcut.muteMicrophone.perform(on: model)
        #expect(!model.takeMicMuted)

        try await startMeteredTake(model)
        SystemShortcut.pauseRecording.perform(on: model)
        #expect(model.recording?.isPaused == true)
        SystemShortcut.pauseRecording.perform(on: model)
        #expect(model.recording?.state == .recording)
        SystemShortcut.addMarker.perform(on: model)
        #expect(model.recording?.markers.count == 1)
        SystemShortcut.muteMicrophone.perform(on: model)
        #expect(model.takeMicMuted)
        SystemShortcut.muteMicrophone.perform(on: model)
        #expect(!model.takeMicMuted)
        await model.discardTake()
    }
}
