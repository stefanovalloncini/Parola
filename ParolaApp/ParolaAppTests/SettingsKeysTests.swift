import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@Suite("Settings pane scope")
struct SettingsPaneScopeTests {

    @Test("every scope has a non-empty label and a stable id")
    func labelsAndIds() {
        for scope in SettingsPaneScope.allCases {
            #expect(scope.label.isEmpty == false)
            #expect(scope.id == scope.rawValue)
        }
    }

    @Test("labels map to their display strings")
    func labelMapping() {
        #expect(SettingsPaneScope.general.label == "General")
        #expect(SettingsPaneScope.words.label == "Words")
        #expect(SettingsPaneScope.automation.label == "MCP & Automation")
        #expect(SettingsPaneScope.autoExport.label == "Auto-Export")
    }

    @Test("the customization pane resets the theme and accent keys")
    func customizationDefaultsKeys() {
        let keys = SettingsPaneScope.customization.defaultsKeys
        #expect(keys.contains("appTheme"))
        #expect(keys.contains("serifTranscript"))
        #expect(keys.contains("appAccentColor"))
        #expect(keys.contains("themeIsCustom"))
        #expect(keys.contains("themeCustomPaletteJSON"))
    }

    @Test("the dictation pane resets the full hotkey and override key set")
    func dictationDefaultsKeys() {
        let keys = SettingsPaneScope.dictation.defaultsKeys
        #expect(keys.contains("dictationEnabled"))
        #expect(keys.contains("dictationKeyCode"))
        #expect(keys.contains("dictationPerAppOverridesJSON"))
        #expect(keys.contains("dictationHudOpacity"))
        #expect(keys.contains("dictationStripSelfCorrections"))
        #expect(keys.contains("dictationPasteDelayMs"))
        #expect(keys.contains("dictationContextSelection"))
        #expect(keys.contains("dictationContextClipboard"))
        #expect(keys.contains("dictationContextScreen"))
    }

    @Test("the shortcuts pane resets the mic hotkey keys")
    func shortcutsDefaultsKeys() {
        let keys = SettingsPaneScope.shortcuts.defaultsKeys
        #expect(keys.contains("micHotkeyEnabled"))
        #expect(keys.contains("micHotkeyKeyCode"))
        #expect(keys.contains("micHotkeyModifiers"))
    }

    @Test("every user-facing settings key belongs to a pane scope")
    func userFacingKeysAreScoped() {
        let scoped = Set(SettingsPaneScope.allCases.flatMap(\.defaultsKeys))
        let expected = [
            "appVisibilityMode", "duplicateImportPolicy", "playSoundWhenFinished",
            "generateCardMetadata", "showAITitles", "showAISummaries",
            "customTitlePrompt", "customSummaryPrompt",
            "themeIsCustom", "themeCustomPaletteJSON",
            "recordingMaxMinutes", "recordingCountInSeconds",
            "autoMuteWhileRecording", "autoPauseMediaWhileRecording",
            "showRecordingStatusItem", "showRecordingPill",
            "dictationHudOpacity", "dictationStripSelfCorrections", "dictationPasteDelayMs",
            "dictationContextSelection", "dictationContextClipboard", "dictationContextScreen",
            "micHotkeyEnabled", "micHotkeyKeyCode", "micHotkeyModifiers",
            "subtitleCaptionLength", "markdownTimestamps", "htmlExportTheme", "txtExportTimestamps",
            "pausePlayerOnAppHidden", "parola.userPrivacyMode", "batchExportFormatOptions",
            "readAloudVoices", "readAloudRate",
        ]
        for key in expected {
            #expect(scoped.contains(key), "\(key) is missing from every pane scope")
        }
    }

    @Test("the summary options belong to no pane, and still export")
    func summaryKeysAreUnscoped() {
        let scoped = Set(SettingsPaneScope.allCases.flatMap(\.defaultsKeys))
        for key in ["summaryOptions", "autostartSummary"] {
            #expect(scoped.contains(key) == false, "\(key) is not shown by any pane, so no pane's reset may clear it")
            #expect(UnscopedSettingsKeys.all.contains(key), "\(key) must still be backed up and reset with the whole app")
        }
    }

    @Test("the export presets library belongs to its pane, and its Reset clears only the export options")
    func exportFormatsKeepsThePresets() {
        #expect(SettingsPaneScope.exportFormats.defaultsKeys.contains("exportPresets"))
        #expect(SettingsPaneScope.exportFormats.resetKeys(features: .all) == ["subtitleCaptionLength", "markdownTimestamps", "txtExportTimestamps", "htmlExportTheme", "hidesPersonalData", "personalDataLeftKinds"])
    }

    @Test("the saved voices and the reading speed belong to the Read Aloud pane, and its Reset clears both")
    func readAloudKeysAreScoped() {
        #expect(SettingsPaneScope.readAloud.defaultsKeys == ["readAloudVoices", "readAloudRate"])
        #expect(SettingsPaneScope.readAloud.resetKeys(features: .all) == ["readAloudVoices", "readAloudRate"])
        #expect(UnscopedSettingsKeys.all.contains("readAloudRate") == false)
        #expect(UnscopedSettingsKeys.all.contains("readAloudVoices") == false)
    }

    @Test("the models storage path stays out of every scope")
    func modelsPathStaysExcluded() {
        let scoped = Set(SettingsPaneScope.allCases.flatMap(\.defaultsKeys))
        #expect(scoped.contains("parola.modelsStoragePath") == false)
    }

    @Test("a key nothing but the app derives stays out of every scope")
    func derivedKeysStayExcluded() {
        // showMenuBarExtra follows appVisibilityMode; exporting or resetting it on its own would
        // hand back a value the next launch overwrites.
        let scoped = Set(SettingsPaneScope.allCases.flatMap(\.defaultsKeys))
        #expect(scoped.contains("showMenuBarExtra") == false)
    }

    @Test("panes with no persisted state expose no reset keys")
    func panesWithoutDefaults() {
        #expect(SettingsPaneScope.integrations.defaultsKeys.isEmpty)
        #expect(SettingsPaneScope.prompts.defaultsKeys.isEmpty)
        #expect(SettingsPaneScope.advanced.defaultsKeys.isEmpty)
    }

    @Test("a pane that holds only a list people made has no Reset to Defaults")
    func listPanesHaveNoReset() {
        let lists: [SettingsPaneScope] = [.watchedFolders, .snippets, .sendTo]
        for scope in lists {
            #expect(scope.resetKeys(features: .all).isEmpty, "\(scope.rawValue) still offers a reset")
        }
        #expect(SettingsPaneScope.words.resetKeys(features: .all) == ["dictationCorrectionsEnabled", "learnsFromFixes"])
        #expect(SettingsPaneScope.ignoredSegments.resetKeys(features: .all) == ["ignoredSegmentRules"])
        #expect(SettingsPaneScope.autoExport.resetKeys(features: .all) == ["autoExportRecording", "autoExportSummary", "autoExportDocument"])
        #expect(SettingsPaneScope.aiServices.resetKeys(features: .all) == ["languageModelSelection", "remoteAIAcknowledged", "parola.userPrivacyMode", "hidesPersonalDataOnline"])
    }

    @Test("a pane with persisted state always offers search keywords")
    func searchKeywordsPresent() {
        for scope in SettingsPaneScope.allCases where scope.defaultsKeys.isEmpty == false {
            #expect(scope.searchKeywords.isEmpty == false)
        }
    }

    @Test("no defaults key is claimed by more than one pane, except controls shown on two panes")
    func defaultsKeysAreDisjoint() {
        // The dictation hotkey shows on Shortcuts and Dictation, the live text model on Live Captions and Record Meetings.
        let sharedKeys: Set<String> = ["dictationKeyCode", "dictationKeyModifiers", "liveTextModel"]
        var seen: Set<String> = []
        for scope in SettingsPaneScope.allCases {
            for key in scope.defaultsKeys where !sharedKeys.contains(key) {
                #expect(seen.contains(key) == false, "key \(key) appears in two panes")
                seen.insert(key)
            }
        }
    }
}

@MainActor
@Suite("Settings reset service", .serialized)
struct SettingsResetServiceTests {

    private let scope = SettingsPaneScope.customization

    // The test host's standard domain is the real app's, which the host's own model and any other Parola process write.
    private func withIsolatedDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
        let previous = DefaultsStore.current
        let suite = temporaryDefaults("test-settings-reset-")
        DefaultsStore.current = suite
        defer { DefaultsStore.current = previous }
        try body(suite)
    }

    @Test("reset removes every defaults key for the scope")
    func resetRemovesScopeKeys() {
        withIsolatedDefaults { defaults in
            for key in scope.defaultsKeys {
                defaults.set("sentinel", forKey: key)
            }
            for key in scope.defaultsKeys {
                #expect(defaults.object(forKey: key) != nil)
            }

            SettingsResetService.reset(scope: scope)

            for key in scope.defaultsKeys {
                #expect(defaults.object(forKey: key) == nil)
            }
        }
    }

    @Test("a pane's reset leaves the folders, rules, presets, destinations, services and marker labels people made")
    func resetKeepsUserLists() {
        let lists = [
            "watchedFolders", "snippets", "wordRules", "correctionRules", "learnedWordsRejected", "ignoredSegmentRules", "findReplaceRules",
            "exportPresets", "destinations", "aiServices", "autoExportRules", "autoExportFolder", "dictationPerAppOverridesJSON",
            "autoTranslateRules", "markerLabels", "personalDataWords",
        ]
        withIsolatedDefaults { defaults in
            for scope in SettingsPaneScope.allCases {
                for key in scope.defaultsKeys(features: .all) {
                    defaults.set("sentinel", forKey: key)
                }

                SettingsResetService.reset(scope: scope)

                for key in scope.defaultsKeys(features: .all) {
                    let kept = defaults.object(forKey: key) != nil
                    let expected = lists.contains(key) && scope != .ignoredSegments
                    #expect(kept == expected, "\(scope.rawValue) reset \(kept ? "kept" : "cleared") \(key)")
                }
            }
        }
    }

    @Test("reset leaves another pane's keys untouched")
    func resetIsScoped() {
        withIsolatedDefaults { defaults in
            let otherKey = "test-reset-isolation"
            defaults.set("keep", forKey: otherKey)
            for key in scope.defaultsKeys {
                defaults.set("clear", forKey: key)
            }

            SettingsResetService.reset(scope: scope)

            #expect(defaults.string(forKey: otherKey) == "keep")
        }
    }

    @Test("reset-all clears every scoped key")
    func resetAllClearsEveryScopedKey() {
        withIsolatedDefaults { defaults in
            let keys = SettingsPaneScope.allCases.flatMap(\.defaultsKeys)
            for key in keys {
                defaults.set("sentinel", forKey: key)
            }

            SettingsResetService.resetAll()

            for key in keys {
                #expect(defaults.object(forKey: key) == nil, "\(key) survived reset-all")
            }
        }
    }

    @Test("Advanced's reset message names the per-app dictation settings it also deletes")
    func resetAllMessageNamesDictationOverrides() {
        #expect(AdvancedPane.resetAllMessage().contains("per-app dictation settings"))
    }

    @Test("reset posts a notification carrying the scope")
    func resetPostsNotification() async {
        await confirmation("scope notification fires") { confirmed in
            let token = NotificationCenter.default.addObserver(
                forName: .parolaSettingsReset,
                object: nil,
                queue: nil
            ) { note in
                if note.object as? SettingsPaneScope == scope {
                    confirmed()
                }
            }
            defer { NotificationCenter.default.removeObserver(token) }

            withIsolatedDefaults { _ in SettingsResetService.reset(scope: scope) }
        }
    }
}

@MainActor
@Suite("Settings export/import", .serialized)
struct SettingsExportServiceTests {

    private func makeSuite() -> (UserDefaults, String) {
        let name = temporarySuiteName("parola.test.export.")
        return (UserDefaults(suiteName: name)!, name)
    }

    @Test("export → .parola-settings JSON → import round-trips every value type")
    func roundTripsAllTypes() throws {
        let (src, srcName) = makeSuite()
        let (dst, dstName) = makeSuite()
        defer {
            UserDefaults.standard.removePersistentDomain(forName: srcName)
            UserDefaults.standard.removePersistentDomain(forName: dstName)
        }

        let blob = Data([0x01, 0x02, 0xFF, 0x00, 0x7E])
        src.set(true, forKey: "useStreaming")
        src.set(49, forKey: "dictationKeyCode")
        src.set("graphite", forKey: "appTheme")
        src.set(blob, forKey: "snippets")

        let payload = SettingsExportService.exportPayload(defaults: src)
        let fileData = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        let reparsed = try #require(try JSONSerialization.jsonObject(with: fileData) as? [String: Any])

        SettingsExportService.apply(reparsed, defaults: dst)

        #expect(dst.bool(forKey: "useStreaming") == true)
        #expect(dst.integer(forKey: "dictationKeyCode") == 49)
        #expect(dst.string(forKey: "appTheme") == "graphite")
        #expect(dst.data(forKey: "snippets") == blob)
    }

    @Test("every scoped key survives export → wipe → import")
    func allScopedKeysRoundTrip() throws {
        let (src, srcName) = makeSuite()
        let (dst, dstName) = makeSuite()
        defer {
            UserDefaults.standard.removePersistentDomain(forName: srcName)
            UserDefaults.standard.removePersistentDomain(forName: dstName)
        }

        let keys = Set(SettingsPaneScope.allCases.flatMap(\.defaultsKeys))
            .subtracting(SettingKey.thisMacOnly.union(SettingKey.onlyItsSwitchTurnsOn).map(\.rawValue))
        for key in keys {
            src.set("sentinel-\(key)", forKey: key)
        }

        let payload = SettingsExportService.exportPayload(defaults: src)
        let fileData = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        let reparsed = try #require(try JSONSerialization.jsonObject(with: fileData) as? [String: Any])

        SettingsExportService.apply(reparsed, defaults: dst)

        for key in keys {
            #expect(dst.string(forKey: key) == "sentinel-\(key)", "\(key) lost in the round-trip")
        }
    }

    @Test("import is additive — keys absent from the file keep their current value")
    func importIsAdditive() {
        let (src, srcName) = makeSuite()
        let (dst, dstName) = makeSuite()
        defer {
            UserDefaults.standard.removePersistentDomain(forName: srcName)
            UserDefaults.standard.removePersistentDomain(forName: dstName)
        }

        src.set("graphite", forKey: "appTheme")
        dst.set(true, forKey: "wordTimestamps")

        SettingsExportService.apply(SettingsExportService.exportPayload(defaults: src), defaults: dst)

        #expect(dst.string(forKey: "appTheme") == "graphite")
        #expect(dst.bool(forKey: "wordTimestamps") == true)
    }

    @Test("import ignores keys outside the settings allow-list")
    func importEnforcesAllowList() {
        let (dst, dstName) = makeSuite()
        defer { UserDefaults.standard.removePersistentDomain(forName: dstName) }

        SettingsExportService.apply(["notASetting": "evil", "appTheme": "graphite"], defaults: dst)

        #expect(dst.object(forKey: "notASetting") == nil)
        #expect(dst.string(forKey: "appTheme") == "graphite")
    }

    @Test("a file names the places it would start sending transcripts to, and none this Mac already uses")
    func importNamesNewPlaces() throws {
        let (src, srcName) = makeSuite()
        let (dst, dstName) = makeSuite()
        defer {
            UserDefaults.standard.removePersistentDomain(forName: srcName)
            UserDefaults.standard.removePersistentDomain(forName: dstName)
        }
        var selection = LanguageModelSelection()
        selection[.summary] = .custom(baseURL: try #require(URL(string: "https://chosen.example/v1")), model: "m")
        selection[.chat] = .localModel(id: "qwen")
        src.writeJSON([
            AnyDestination.webhook(WebhookDestination(name: "Hook", autoSend: true, urlText: "https://hooks.example/one")),
            .webhook(WebhookDestination(name: "Here", urlText: "http://localhost:9/hook")),
        ], for: .destinations)
        src.writeJSON([
            AIServiceConfig(kind: .custom, name: "Lab", endpoint: URL(string: "https://models.example/v1"), model: "m"),
            AIServiceConfig(kind: .groq, name: "Mine", model: "m"),
            AIServiceConfig(kind: .ollama, name: "Ollama", model: "llama3"),
        ], for: .aiServices)
        src.writeJSON(selection, for: .languageModelSelection)
        let payload = SettingsExportService.exportPayload(defaults: src)

        #expect(SettingsExportService.newPlaces(in: payload, defaults: dst) == ["hooks.example", "models.example", "Groq", "chosen.example"])
        #expect(SettingsExportService.newPlaces(in: payload, defaults: src).isEmpty)
        #expect(SettingsExportService.newPlaces(in: ["appTheme": "dark"], defaults: dst).isEmpty)
    }

    @Test("a value no setting can hold is left out, and the rest of the file is taken")
    func importSkipsUnstorableValues() {
        let (dst, dstName) = makeSuite()
        defer { UserDefaults.standard.removePersistentDomain(forName: dstName) }
        dst.set("txt", forKey: "batchExportFormats")

        SettingsExportService.apply(["batchExportFormats": NSNull(), "snippets": ["a": NSNull()], "appTheme": "dark"], defaults: dst)

        #expect(dst.string(forKey: "batchExportFormats") == "txt")
        #expect(dst.object(forKey: "snippets") == nil)
        #expect(dst.string(forKey: "appTheme") == "dark")
    }

    @Test("this Mac's microphone stays out of a backup, and one in a file is not applied")
    func microphoneStaysOnThisMac() {
        let (src, srcName) = makeSuite()
        let (dst, dstName) = makeSuite()
        defer {
            UserDefaults.standard.removePersistentDomain(forName: srcName)
            UserDefaults.standard.removePersistentDomain(forName: dstName)
        }
        src.set("BuiltInMicrophoneDevice", forKey: SettingKey.inputDeviceUID.rawValue)
        dst.set("USBHeadset", forKey: SettingKey.inputDeviceUID.rawValue)

        #expect(SettingsExportService.exportPayload(defaults: src)[SettingKey.inputDeviceUID.rawValue] == nil)
        SettingsExportService.apply([SettingKey.inputDeviceUID.rawValue: "BuiltInMicrophoneDevice"], defaults: dst)
        #expect(dst.string(forKey: SettingKey.inputDeviceUID.rawValue) == "USBHeadset")
    }

    @Test("export skips keys with no stored value")
    func exportSkipsUnsetKeys() {
        let (src, srcName) = makeSuite()
        defer { UserDefaults.standard.removePersistentDomain(forName: srcName) }

        src.set("graphite", forKey: "appTheme")
        let payload = SettingsExportService.exportPayload(defaults: src)

        #expect(payload["appTheme"] as? String == "graphite")
        #expect(payload["useStreaming"] == nil)
    }

    @Test("the serif transcript switch is exported and imported")
    func serifTranscriptRoundTrips() {
        let (src, srcName) = makeSuite()
        let (dst, dstName) = makeSuite()
        defer {
            UserDefaults.standard.removePersistentDomain(forName: srcName)
            UserDefaults.standard.removePersistentDomain(forName: dstName)
        }

        src.set(true, forKey: "serifTranscript")
        let payload = SettingsExportService.exportPayload(defaults: src)
        #expect(payload["serifTranscript"] as? Bool == true)

        SettingsExportService.apply(payload, defaults: dst)
        #expect(dst.bool(forKey: "serifTranscript") == true)
    }
}
