import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("UserSettings")
struct UserSettingsTests {
    @Test("two writes land under their keys")
    func twoWritesLandUnderTheirKeys() {
        let defaults = temporaryDefaults()
        let settings = UserSettings(defaults: defaults)

        settings.appTheme = "dark"
        settings.serifTranscript = true

        #expect(defaults.string(forKey: SettingKey.appTheme.rawValue) == "dark")
        #expect(defaults.bool(forKey: SettingKey.serifTranscript.rawValue))
    }

    @Test("a rate off the list becomes 1 and is reported with it")
    func readAloudRateSnaps() {
        let defaults = temporaryDefaults()
        let settings = UserSettings(defaults: defaults)
        var reported: [UserSettings.Change] = []
        settings.reportChanges { reported.append($0) }

        settings.readAloudRate = 1.1
        #expect(settings.readAloudRate == 1)
        #expect(defaults.double(forKey: SettingKey.readAloudRate.rawValue) == 1)
        #expect(reported == [.readAloudRate])

        settings.readAloudRate = 1.5
        #expect(defaults.double(forKey: SettingKey.readAloudRate.rawValue) == 1.5)
        #expect(reported == [.readAloudRate, .readAloudRate])
    }

    @Test("an unchanged set of voices writes nothing")
    func unchangedVoicesWriteNothing() {
        let defaults = temporaryDefaults()
        let settings = UserSettings(defaults: defaults)
        let key = SettingKey.readAloudVoices.rawValue

        settings.readAloudVoices = ["en": .appleAutomatic]
        #expect(defaults.object(forKey: key) != nil)

        defaults.removeObject(forKey: key)
        settings.readAloudVoices = ["en": .appleAutomatic]
        #expect(defaults.object(forKey: key) == nil)
    }

    private struct Row {
        let key: SettingKey
        let write: @MainActor (UserSettings) -> Void
        let storedWhenReported: Bool
    }

    private func row(for change: UserSettings.Change) -> Row {
        switch change {
        case .readAloudRate:
            Row(key: .readAloudRate, write: { $0.readAloudRate = 1.5 }, storedWhenReported: true)
        case .learnsFromFixes:
            Row(key: .learnsFromFixes, write: { $0.learnsFromFixes = !SettingKey.learnsFromFixes.defaultBool }, storedWhenReported: true)
        case .voiceRecognitionEnabled:
            Row(key: .voiceRecognitionEnabled, write: { $0.voiceRecognitionEnabled = !SettingKey.voiceRecognitionEnabled.defaultBool }, storedWhenReported: true)
        case .sparkleAutomatic:
            Row(key: .sparkleAutomatic, write: { $0.sparkleAutomatic = !SettingKey.sparkleAutomatic.defaultBool }, storedWhenReported: false)
        case .liveCaptionsSource:
            Row(key: .liveCaptionsSource, write: { $0.liveCaptionsSourceRaw = SettingKey.liveCaptionsSource.defaultString + "x" }, storedWhenReported: true)
        case .liveCaptionsTranslateTarget:
            Row(key: .liveCaptionsTranslateTarget, write: { $0.liveCaptionsTranslateTarget = SettingKey.liveCaptionsTranslateTarget.defaultString + "x" }, storedWhenReported: true)
        case .showAITitles:
            Row(key: .showAITitles, write: { $0.showAITitles = !SettingKey.showAITitles.defaultBool }, storedWhenReported: true)
        case .showAISummaries:
            Row(key: .showAISummaries, write: { $0.showAISummaries = !SettingKey.showAISummaries.defaultBool }, storedWhenReported: true)
        case .appVisibilityMode:
            Row(key: .appVisibilityMode, write: { $0.appVisibilityModeRaw = SettingKey.appVisibilityMode.defaultString + "x" }, storedWhenReported: true)
        case .selectedModel:
            Row(key: .selectedModel, write: { $0.selectedModel = ModelCatalog.defaultModelID() + "x" }, storedWhenReported: true)
        case .selectedLanguageRaw:
            Row(key: .selectedLanguageRaw, write: { $0.selectedLanguageRaw = SettingKey.selectedLanguageRaw.defaultString + "x" }, storedWhenReported: true)
        }
    }

    @Test("a write to each reporting setting reports its own change, on the right side of the write", arguments: UserSettings.Change.allCases)
    func eachSettingReportsItsOwnChange(_ change: UserSettings.Change) {
        let defaults = temporaryDefaults()
        let settings = UserSettings(defaults: defaults)
        let row = row(for: change)
        var reports: [(change: UserSettings.Change, stored: Bool)] = []
        settings.reportChanges { reported in
            reports.append((reported, defaults.object(forKey: row.key.rawValue) != nil))
        }

        row.write(settings)

        #expect(reports.map(\.change) == [change])
        #expect(reports.map(\.stored) == [row.storedWhenReported])
        #expect(defaults.object(forKey: row.key.rawValue) != nil)
    }

    @Test("with no handler registered a change is stored and nothing else happens")
    func noHandlerIsHarmless() {
        let defaults = temporaryDefaults()
        let settings = UserSettings(defaults: defaults)

        settings.sparkleAutomatic = !SettingKey.sparkleAutomatic.defaultBool
        settings.voiceRecognitionEnabled = !SettingKey.voiceRecognitionEnabled.defaultBool
        settings.liveCaptionsTranslateTarget = "fr"

        #expect(defaults.object(forKey: SettingKey.sparkleAutomatic.rawValue) != nil)
        #expect(defaults.object(forKey: SettingKey.voiceRecognitionEnabled.rawValue) != nil)
        #expect(defaults.string(forKey: SettingKey.liveCaptionsTranslateTarget.rawValue) == "fr")
    }
}
