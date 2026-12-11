import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
@Suite("Dictation typed into Chromium browsers")
struct DictationChromiumTypingTests {
    private let chrome = "com.google.Chrome"

    private func makeModel() -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("dictation-chromium"))
        model.settings.dictationPerAppOverridesJSON = "{}"
        return model
    }

    private func typesInto(_ model: AppModel, _ bundleID: String) -> Bool? {
        let binding = model.dictationPipelineConfiguration().bind?(DictationTarget(processID: 42, bundleID: bundleID))
        return (binding?.inserter as? TargetedTextInserter).map { $0.base is KeystrokeTextInserter }
    }

    @Test("Chromium browsers default to Keystrokes, every other app to Paste")
    func defaults() {
        for bundleID in [chrome, "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser", "com.vivaldi.Vivaldi"] {
            #expect(AppModel.defaultDictationInsertion(forBundleID: bundleID) == .keystroke, "\(bundleID)")
        }
        for bundleID in ["com.apple.Safari", "com.tinyspeck.slackmacgap", "org.mozilla.firefox"] {
            #expect(AppModel.defaultDictationInsertion(forBundleID: bundleID) == .paste, "\(bundleID)")
        }
        #expect(AppModel.defaultDictationInsertion(forBundleID: nil) == .paste)
    }

    @Test("a take in Chrome is typed until the user picks Paste for it, and that pick is kept")
    func userPickWins() {
        let model = makeModel()
        #expect(typesInto(model, chrome) == true)
        #expect(typesInto(model, "com.apple.Safari") == false)
        #expect(model.dictationOverrideInsertion(for: chrome) == .keystroke)

        model.setDictationOverrideInsertion(.paste, for: chrome)
        #expect(model.dictationOverrideInsertion(for: chrome) == .paste)
        #expect(model.defaultDictationWorkflow(for: chrome).insertion == .paste)
        #expect(typesInto(model, chrome) == false)

        model.setDictationOverrideInsertion(.keystroke, for: chrome)
        #expect(typesInto(model, chrome) == true)
    }

    @Test("adding Chrome to the app list keeps it typed")
    func registeredChromeTypes() {
        let model = makeModel()
        model.registerDictationOverrideApp(chrome)
        #expect(model.dictationWorkflows()[chrome] != nil)
        #expect(model.dictationOverrideInsertion(for: chrome) == .keystroke)
        #expect(typesInto(model, chrome) == true)
    }

    @Test("terminals default to Keystrokes with line breaks typed as spaces, and a pick of Paste for one still wins")
    func terminalsTypeUnlessPicked() throws {
        let model = makeModel()
        for bundleID in ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
                         "com.github.wez.wezterm", "net.kovidgoyal.kitty", "org.alacritty"] {
            #expect(AppModel.defaultDictationInsertion(forBundleID: bundleID) == .keystroke, "\(bundleID)")
        }
        let terminal = "com.apple.Terminal"
        let binding = model.dictationPipelineConfiguration().bind?(DictationTarget(processID: 42, bundleID: terminal))
        let keystrokes = try #require((binding?.inserter as? TargetedTextInserter)?.base as? KeystrokeTextInserter)
        #expect(keystrokes.flattensLineBreaks)

        let browser = model.dictationPipelineConfiguration().bind?(DictationTarget(processID: 42, bundleID: chrome))
        let browserKeystrokes = try #require((browser?.inserter as? TargetedTextInserter)?.base as? KeystrokeTextInserter)
        #expect(!browserKeystrokes.flattensLineBreaks)

        model.setDictationOverrideInsertion(.paste, for: terminal)
        #expect(typesInto(model, terminal) == false)
    }
}
