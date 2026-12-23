import AppKit
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// Settings draws the system's controls, so a pane has one button style and its lists read like System Settings.
@MainActor
@Suite("Settings native controls", .serialized)
struct SettingsNativeControlsTests {
    /// The app's own drawn buttons; a Settings pane uses none of them.
    nonisolated static let appButtonStyles = ["DSPillButtonStyle", "DSIconChipButtonStyle", "GlyphButtonStyle"]

    nonisolated static let localModelsFiles = [
        "Views/ModelsSettingsPane",
        "Views/ModelCardRow",
        "Views/Settings/Models/ComingRow",
        "Views/Settings/Models/DownloadedEmpty",
        "Views/Settings/Models/EarlierDownloadRow",
        "Views/Settings/Models/ModelFamily",
        "Views/Settings/Models/OrphansRow",
        "Views/Settings/Models/StorageRow",
        "Views/Settings/Models/UsageRow",
    ]

    /// Every file Settings draws from: the panes, their rows and editors, and the Local Models files outside the folder.
    nonisolated static var settingsFiles: [String] {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ParolaApp")
        let folder = app.appendingPathComponent("Views/Settings")
        let depth = folder.resolvingSymlinksInPath().pathComponents.count
        let found = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
            .map { $0.resolvingSymlinksInPath().deletingPathExtension().pathComponents.dropFirst(depth) }
            .map { "Views/Settings/" + $0.joined(separator: "/") } ?? []
        return (found + ["Views/SettingsView"] + localModelsFiles).sorted()
    }

    private static func source(_ name: String) throws -> String {
        let path = #filePath.replacingOccurrences(
            of: "ParolaAppTests/SettingsNativeControlsTests.swift", with: "ParolaApp/\(name).swift"
        )
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    @Test("Local Models' rows and storage line draw the system's buttons", arguments: localModelsFiles)
    func localModelsButtonsAreNative(_ file: String) throws {
        let text = try Self.source(file)
        let drawn = Self.appButtonStyles.filter { text.contains($0) }
        #expect(drawn.isEmpty, "\(file) still draws \(drawn)")
    }

    @Test("every Settings pane draws the system's buttons, toggles and pickers, so a pane has one button style",
          arguments: settingsFiles)
    func settingsControlsAreNative(_ file: String) throws {
        let text = try Self.source(file)
        let drawn = Self.appButtonStyles.filter { text.contains($0) }
        #expect(drawn.isEmpty, "\(file) still draws \(drawn)")
        let chips = text.ranges(of: /\bChip\(/).count
        #expect(chips == 0, "\(file) still draws \(chips) app chips")
    }

    @Test("Local Models: search, the filter and sort sit on one line right above the first list, not in a box of their own")
    func localModelsControlsHeadTheList() async throws {
        let model = AppModel(bootstrap: AppBootstrap(
            mode: .test, library: makeTempLibraryURL("local-models-controls"), defaultsOverride: temporaryDefaults(),
            sideEffects: [], filePicker: TestFilePicker(), clock: ContinuousClock()
        ))
        let hosted = HostedWindow(ModelsSettingsPane().environment(model), width: 760, height: 2400)
        defer { hosted.close() }
        await model.awaitModelListRefresh()
        hosted.host.layoutSubtreeIfNeeded()
        let found = HostedAccessibility.elements(in: hosted.host)
        func leaf(_ suffix: String) -> HostedAccessibility.Element? {
            found.first { $0.identifier?.hasSuffix(suffix) == true }
        }
        let search = try #require(leaf("Models.TextField.Search"))
        let filter = try #require(leaf("Models.Picker.Filter"), "the filter isn't a native picker")
        let sort = try #require(leaf("ModelsSettings.Menu.Sort"))
        let titles = [String(localized: "On This Mac"), String(localized: "More models")]
        let headings = found.filter { element in element.words.contains { titles.contains($0) } }
        let first = try #require(headings.max { $0.frame.maxY < $1.frame.maxY }, "no list heading")
        #expect(abs(search.frame.midY - filter.frame.midY) < 8, "the filter sits on its own line")
        #expect(abs(search.frame.midY - sort.frame.midY) < 8, "sort sits on its own line")
        #expect(search.frame.minY > first.frame.maxY, "the controls aren't above the first list")
        #expect(search.frame.minY - first.frame.maxY < 24, "the controls sit \(search.frame.minY - first.frame.maxY) pt above the first list")
    }

    @Test("Local Models' search keeps the keyboard while a query empties On This Mac, and while it matches nothing")
    func localModelsSearchKeepsTheKeyboard() async throws {
        let model = AppModel(bootstrap: AppBootstrap(
            mode: .test, library: makeTempLibraryURL("local-models-search-focus"), defaultsOverride: temporaryDefaults(),
            sideEffects: [], filePicker: TestFilePicker(), clock: ContinuousClock()
        ))
        let hosted = HostedWindow(ModelsSettingsPane().environment(model), width: 760, height: 2400)
        defer { hosted.close() }
        await model.awaitModelListRefresh()
        let installed: Set<String> = ["openai_whisper-tiny", "apple-speech-analyzer"]
        model.availableModels = model.availableModels.map { info in
            var info = info
            info.isInstalled = installed.contains(info.name)
            return info
        }
        let onThisMac = String(localized: "On This Mac")
        func shows(_ words: String) -> Bool {
            hosted.host.layoutSubtreeIfNeeded()
            return HostedAccessibility.words(in: hosted.host).contains(words)
        }
        func searchField() -> NSTextField? {
            hosted.host.layoutSubtreeIfNeeded()
            let object = HostedAccessibility.elements(in: hosted.host)
                .first { $0.identifier?.hasSuffix("Models.TextField.Search") == true }?.object
            return object as? NSTextField ?? (object as? NSCell)?.controlView as? NSTextField
        }
        func editedField() -> NSTextField? {
            (hosted.window.firstResponder as? NSTextView)?.delegate as? NSTextField
        }
        func type(_ text: String) async {
            for letter in text {
                guard let editor = hosted.window.firstResponder as? NSTextView else { return }
                editor.insertText(String(letter), replacementRange: editor.selectedRange())
                await settle(for: .milliseconds(60))
            }
        }
        let listed = await waitUntil { shows(onThisMac) }
        try #require(listed)
        let field = try #require(searchField())
        #expect(hosted.window.makeFirstResponder(field))
        try #require(editedField() === field, "the search field never took the keyboard")

        await type("l")
        #expect(shows(onThisMac), "“l” should still match Apple Speech")
        await type("a")
        let emptied = await waitUntil { !shows(onThisMac) }
        #expect(emptied, "“la” should leave On This Mac with nothing")
        await type("rge")
        let afterEmptying = editedField()
        #expect(afterEmptying != nil && afterEmptying === searchField(), "the keyboard left the search field: \(String(describing: hosted.window.firstResponder))")
        #expect(searchField()?.stringValue == "large", "the field reads \(searchField()?.stringValue ?? "nothing")")

        await type("qq")
        let unmatched = await waitUntil { !shows(String(localized: "More models")) }
        #expect(unmatched, "“largeqq” still matches a model")
        let afterNothing = editedField()
        #expect(afterNothing != nil && afterNothing === searchField(), "the keyboard left the search field: \(String(describing: hosted.window.firstResponder))")
        for _ in 0..<2 {
            (hosted.window.firstResponder as? NSTextView)?.deleteBackward(nil)
            await settle(for: .milliseconds(60))
        }
        #expect(searchField()?.stringValue == "large", "Backspace didn't reach the field: \(searchField()?.stringValue ?? "nothing")")
        let back = await waitUntil { shows(String(localized: "More models")) }
        #expect(back)
    }

    @Test("Transcription Defaults' model and language are native pop-ups, named by their rows, showing the current pick")
    func transcriptionDefaultsPopUps() async throws {
        let model = AppModel(bootstrap: AppBootstrap(
            mode: .test, library: makeTempLibraryURL("defaults-popups"), defaultsOverride: temporaryDefaults(),
            sideEffects: [], filePicker: TestFilePicker(), clock: ContinuousClock()
        ))
        await model.awaitModelListRefresh()
        model.settings.selectedLanguage = "it"
        let hosted = HostedWindow(TranscriptionDefaultsPane().environment(model), width: 760, height: 1400)
        defer { hosted.close() }
        let found = HostedAccessibility.elements(in: hosted.host)
        let popUp = NSAccessibility.Role.popUpButton.rawValue
        let modelPicker = try #require(found.first { $0.identifier?.hasSuffix("TranscriptionDefaults.Picker.Model") == true })
        let languagePicker = try #require(found.first { $0.identifier?.hasSuffix("TranscriptionDefaults.Picker.Language") == true })
        #expect(modelPicker.role == popUp, "the model picker reads as \(modelPicker.role ?? "nothing")")
        #expect(languagePicker.role == popUp, "the language picker reads as \(languagePicker.role ?? "nothing")")
        #expect(modelPicker.name == String(localized: "Default model"))
        #expect(languagePicker.name == String(localized: "Default language"))
        let current = ModelCatalog.variant(id: model.settings.selectedModel)?.displayName ?? model.settings.selectedModel
        #expect(modelPicker.value == current)
        #expect(languagePicker.value == SupportedLanguages.displayName(for: "it"))
    }
}
