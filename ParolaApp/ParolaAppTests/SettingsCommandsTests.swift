import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Bridge settings commands")
struct SettingsCommandsTests {

    private func makeRig() throws -> (AppModel, ParolaAutomationServer, AutomationContext, [String: AutomationCommand]) {
        let model = AppModel(
            skipBootstrap: true,
            defaults: temporaryDefaults(),
            libraryURL: makeTempLibraryURL("settingscommands")
        )
        let server = try ParolaAutomationServer(model: model)
        let context = AutomationContext(model: model, server: server)
        let commands = Dictionary(uniqueKeysWithValues: server.settingsCommands().map { ($0.name, $0) })
        return (model, server, context, commands)
    }

    private func run(
        _ commands: [String: AutomationCommand],
        _ name: String,
        _ args: [String: AutomationValue],
        _ context: AutomationContext
    ) async throws -> AutomationValue {
        let command = try #require(commands[name])
        return try await command.handler(command.validate(AutomationArgs(args)), context)
    }

    @Test("category 'all' shows the whole Library page")
    func setLibraryFilterAll() async throws {
        let (model, server, context, commands) = try makeRig()
        model.route = .batch

        let result = try await run(commands, "setLibraryFilter", ["category": .string("all")], context)
        withExtendedLifetime(server) {}

        #expect(model.libraryFilter == nil)
        #expect(model.isBrowsingLibrary)
        #expect(model.route == .transcript)
        #expect(result == .object([
            "libraryFilter": .string("all"),
            "libraryBrowsingAll": .bool(true),
        ]))
        guard case .object(let state) = server.snapshotState() else {
            Issue.record("snapshotState should return an object")
            return
        }
        #expect(state["libraryBrowsingAll"] == .bool(true))
    }

    @Test("category 'all' over an open transcript replies once the Library page is up")
    func setLibraryFilterAllOverATranscript() async throws {
        let (model, server, context, commands) = try makeRig()
        model.transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "still open")],
            language: "en",
            modelName: "stub"
        )
        model.phase = .ready

        let result = try await run(commands, "setLibraryFilter", ["category": .string("all")], context)
        withExtendedLifetime(server) {}

        #expect(model.transcript == nil)
        #expect(result == .object([
            "libraryFilter": .string("all"),
            "libraryBrowsingAll": .bool(true),
        ]))
    }

    @Test("a category filter leaves the whole library behind")
    func setLibraryFilterCategory() async throws {
        let (model, server, context, commands) = try makeRig()

        let result = try await run(commands, "setLibraryFilter", ["category": .string("meeting")], context)
        withExtendedLifetime(server) {}

        #expect(model.libraryFilter == .meeting)
        #expect(model.route == .transcript)
        #expect(result == .object([
            "libraryFilter": .string("meeting"),
            "libraryBrowsingAll": .bool(false),
        ]))
    }

    @Test("an empty category shows the whole Library page and clears the search")
    func setLibraryFilterCleared() async throws {
        let (model, server, context, commands) = try makeRig()
        model.libraryFilter = .dictation
        model.searchQuery = "bianchi"

        let result = try await run(commands, "setLibraryFilter", ["category": .string("")], context)
        withExtendedLifetime(server) {}

        #expect(model.libraryFilter == nil)
        #expect(model.route == .transcript)
        #expect(model.searchQuery.isEmpty)
        #expect(result == .object([
            "libraryFilter": .string(""),
            "libraryBrowsingAll": .bool(true),
        ]))
    }

    @Test("an unknown category is still rejected")
    func setLibraryFilterUnknown() async throws {
        let (_, server, context, commands) = try makeRig()
        await #expect(throws: AutomationError.self) {
            _ = try await run(commands, "setLibraryFilter", ["category": .string("podcasts")], context)
        }
        withExtendedLifetime(server) {}
    }

    @Test("whether the inspector's Details and Insights are open is writable through the bridge, and the old tab key is gone")
    func inspectorDisclosuresAreWritable() async throws {
        let (model, server, context, commands) = try makeRig()

        for key in [InspectorVisibility.detailsExpandedKey, InspectorVisibility.insightsExpandedKey] {
            _ = try await run(commands, "setSetting", ["key": .string(key), "value": .bool(true)], context)
            #expect(model.defaults.bool(forKey: key), "\(key)")
        }
        do {
            _ = try await run(commands, "setSetting", ["key": .string("inspectorMode"), "value": .string("info")], context)
            Issue.record("inspectorMode was accepted with no tab left to pick")
        } catch {}
        withExtendedLifetime(server) {}
    }

    @Test("the bridge can turn the library's date groups off, and a backup keeps the choice")
    func groupByDateIsWritable() async throws {
        let (model, server, context, commands) = try makeRig()
        #expect(model.settings.libraryGroupsByDate)

        _ = try await run(
            commands,
            "setSetting",
            ["key": .string("libraryGroupsByDate"), "value": .bool(false)],
            context
        )
        withExtendedLifetime(server) {}

        #expect(!model.settings.libraryGroupsByDate)
        #expect(UnscopedSettingsKeys.all.contains("libraryGroupsByDate"))
    }

    @Test("a write applies that key alone")
    func writeAppliesOneKey() async throws {
        let (model, server, context, commands) = try makeRig()
        await model.refreshLibraryAndWait()
        model.defaults.set(false, forKey: "karaokeHighlight")
        let version = model.libraryVersion

        _ = try await run(commands, "setSetting", ["key": .string("libraryGroupsByDate"), "value": .bool(false)], context)
        withExtendedLifetime(server) {}

        #expect(!model.settings.libraryGroupsByDate)
        #expect(model.settings.karaokeHighlight)
        #expect(model.libraryVersion == version)
    }

    @Test("a wrong value is refused and stores nothing")
    func wrongValueIsRefused() async throws {
        let (model, server, context, commands) = try makeRig()
        let attempts: [(key: String, value: AutomationValue)] = [
            ("dictationKeyCode", .string("F5")),
            ("appVisibilityMode", .string("sideways")),
            ("readAloudRate", .int(3)),
            ("automationBridgeEnabled", .bool(false)),
            ("useStreaming", .null),
        ]
        let storedBefore = attempts.map { AutomationValue(model.defaults.object(forKey: $0.key)) }

        for attempt in attempts {
            await #expect(throws: AutomationError.self, "\(attempt.key)") {
                _ = try await run(commands, "setSetting", ["key": .string(attempt.key), "value": attempt.value], context)
            }
        }
        await #expect(throws: AutomationError.self, "a call with no value") {
            _ = try await run(commands, "setSetting", ["key": .string("useStreaming")], context)
        }
        withExtendedLifetime(server) {}

        #expect(model.settings.dictationKeyCode == 54)
        #expect(model.settings.appVisibilityMode == .dockAndMenuBar)
        #expect(model.settings.readAloudRate == 1)
        #expect(model.settings.automationBridgeEnabled == AppModel.defaultBridgeEnabled)
        #expect(attempts.map { AutomationValue(model.defaults.object(forKey: $0.key)) } == storedBefore)
    }

    @Test("every bridge key takes back the value getSettings reports for it")
    func bridgeKeysTakeTheirOwnValue() async throws {
        let (model, server, context, commands) = try makeRig()
        let getSettings = try #require(server.coreCommands().first { $0.name == "getSettings" })
        let reported = try await getSettings.handler(getSettings.validate(AutomationArgs([:])), context)
        guard case .object(let settings) = reported else {
            Issue.record("getSettings should return an object")
            return
        }

        var written = 0
        for (key, value) in settings where key != "watchedFolders" && value != .null {
            _ = try await run(commands, "setSetting", ["key": .string(key), "value": value], context)
            written += 1
        }
        await model.awaitModelListRefresh()
        withExtendedLifetime(server) {}

        #expect(written > 30)
        #expect(settings["automationBridgeEnabled"] == nil)
    }

    @Test("a valid key code is stored and applied")
    func keyCodeIsStored() async throws {
        let (model, server, context, commands) = try makeRig()

        _ = try await run(commands, "setSetting", ["key": .string("dictationKeyCode"), "value": .double(97)], context)
        withExtendedLifetime(server) {}

        #expect(model.settings.dictationKeyCode == 97)
        #expect(model.defaults.integer(forKey: "dictationKeyCode") == 97)
    }

    @Test("the effects only the full reload used to give still happen")
    func effectsOfTheOldReloadStillHappen() async throws {
        let previousTheme = DS.theme
        defer { DS.theme = previousTheme }
        let (model, server, context, commands) = try makeRig()
        await model.awaitModelListRefresh()

        model.defaults.set(true, forKey: "introductionComplete")
        model.introduction.reloadFromDefaults()
        #expect(model.introduction.isComplete)
        _ = try await run(commands, "setSetting", ["key": .string("introductionComplete"), "value": .bool(false)], context)
        #expect(!model.introduction.isComplete)

        let revision = model.themeRevision
        _ = try await run(commands, "setSetting", ["key": .string("appAccentColor"), "value": .string("teal")], context)
        #expect(model.settings.appAccentRaw == "teal")
        #expect(model.themeRevision == revision + 1)

        _ = try await run(commands, "setSetting", ["key": .string("selectedModel"), "value": .string("totally-uninstalled-model")], context)
        await model.awaitModelListRefresh()
        #expect(model.settings.selectedModel != "totally-uninstalled-model")
        withExtendedLifetime(server) {}
    }

    @Test("a key outside the allowlist is refused")
    func unknownSettingRefused() async throws {
        let (_, server, context, commands) = try makeRig()
        await #expect(throws: AutomationError.self) {
            _ = try await run(
                commands,
                "setSetting",
                ["key": .string("libraryURL"), "value": .string("/tmp")],
                context
            )
        }
        withExtendedLifetime(server) {}
    }

    @Test("setInputDevice saves a listed microphone, the system default, and refuses a UID that isn't there")
    func setInputDevice() async throws {
        let (model, server, context, commands) = try makeRig()
        model.inputDevicesLookup = {
            [AudioInputDevice(uid: "BuiltIn", name: "MacBook Pro Microphone", isDefault: true),
             AudioInputDevice(uid: "BlackHole2ch_UID", name: "BlackHole 2ch", isDefault: false)]
        }

        let picked = try await run(commands, "setInputDevice", ["uid": .string("BlackHole2ch_UID")], context)
        #expect(model.inputDeviceUID == "BlackHole2ch_UID")
        guard case .object(let reply) = picked, case .array(let devices) = reply["devices"] else {
            Issue.record("setInputDevice should reply with the devices")
            return
        }
        #expect(devices.count == 2)

        await #expect(throws: AutomationError.self) {
            _ = try await run(commands, "setInputDevice", ["uid": .string("Unplugged_UID")], context)
        }
        #expect(model.inputDeviceUID == "BlackHole2ch_UID")

        _ = try await run(commands, "setInputDevice", ["uid": .string("")], context)
        #expect(model.inputDeviceUID == "")
        withExtendedLifetime(server) {}
    }
}
