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
        let reportsARepeat: Bool
        var firstWriteReports: [UserSettings.Change]?
        var repeatWriteReports: [UserSettings.Change]?
    }

    private func row(for change: UserSettings.Change) -> Row {
        switch change {
        case .readAloudRate:
            Row(key: .readAloudRate, write: { $0.readAloudRate = 1.5 }, storedWhenReported: true, reportsARepeat: true)
        case .learnsFromFixes:
            Row(key: .learnsFromFixes, write: { $0.learnsFromFixes = !SettingKey.learnsFromFixes.defaultBool }, storedWhenReported: true, reportsARepeat: true)
        case .voiceRecognitionEnabled:
            Row(key: .voiceRecognitionEnabled, write: { $0.voiceRecognitionEnabled = !SettingKey.voiceRecognitionEnabled.defaultBool }, storedWhenReported: true, reportsARepeat: true)
        case .sparkleAutomatic:
            Row(key: .sparkleAutomatic, write: { $0.sparkleAutomatic = !SettingKey.sparkleAutomatic.defaultBool }, storedWhenReported: false, reportsARepeat: true)
        case .liveCaptionsSource:
            Row(key: .liveCaptionsSource, write: { $0.liveCaptionsSourceRaw = SettingKey.liveCaptionsSource.defaultString + "x" }, storedWhenReported: true, reportsARepeat: true)
        case .liveCaptionsTranslateTarget:
            Row(key: .liveCaptionsTranslateTarget, write: { $0.liveCaptionsTranslateTarget = SettingKey.liveCaptionsTranslateTarget.defaultString + "x" }, storedWhenReported: true, reportsARepeat: true)
        case .showAITitles:
            Row(key: .showAITitles, write: { $0.showAITitles = .never }, storedWhenReported: true, reportsARepeat: true)
        case .showAISummaries:
            Row(key: .showAISummaries, write: { $0.showAISummaries = !SettingKey.showAISummaries.defaultBool }, storedWhenReported: true, reportsARepeat: true)
        case .appVisibilityMode:
            Row(key: .appVisibilityMode, write: { $0.appVisibilityModeRaw = SettingKey.appVisibilityMode.defaultString + "x" }, storedWhenReported: true, reportsARepeat: true)
        case .selectedModel:
            Row(key: .selectedModel, write: { $0.selectedModel = ModelCatalog.defaultModelID() + "x" }, storedWhenReported: true, reportsARepeat: true)
        case .selectedLanguageRaw:
            Row(key: .selectedLanguageRaw, write: { $0.selectedLanguage = SettingKey.selectedLanguageRaw.defaultString + "x" }, storedWhenReported: true, reportsARepeat: true)
        case .dictationHistoryEnabled:
            Row(key: .dictationHistoryEnabled, write: { $0.dictationHistoryEnabled = !SettingKey.dictationHistoryEnabled.defaultBool }, storedWhenReported: true, reportsARepeat: false)
        case .dictationHistoryRetentionRaw:
            Row(key: .dictationHistoryRetentionRaw, write: { $0.dictationHistoryRetentionRaw = SettingKey.dictationHistoryRetentionRaw.defaultString + "x" }, storedWhenReported: true, reportsARepeat: false)
        case .dictationHistoryKeepsAudio:
            Row(key: .dictationHistoryKeepsAudio, write: { $0.dictationHistoryKeepsAudio = !SettingKey.dictationHistoryKeepsAudio.defaultBool }, storedWhenReported: true, reportsARepeat: false)
        case .dictationEnabled:
            Row(key: .dictationEnabled, write: { $0.dictationEnabled = !SettingKey.dictationEnabled.defaultBool }, storedWhenReported: true, reportsARepeat: true)
        case .dictationModeRaw:
            Row(key: .dictationModeRaw, write: { $0.dictationModeRaw = SettingKey.dictationModeRaw.defaultString + "x" }, storedWhenReported: true, reportsARepeat: true)
        case .dictationModel:
            Row(key: .dictationModel, write: { $0.dictationModelRaw = SettingKey.dictationModel.defaultString + "x" }, storedWhenReported: true, reportsARepeat: true)
        case .dictationIndicatorStyleRaw:
            Row(key: .dictationIndicatorStyleRaw, write: { $0.dictationIndicatorStyleRaw = SettingKey.dictationIndicatorStyleRaw.defaultString + "x" }, storedWhenReported: true, reportsARepeat: true)
        case .dictationPerAppOverridesJSON:
            Row(key: .dictationPerAppOverridesJSON, write: { $0.dictationPerAppOverridesJSON = SettingKey.dictationPerAppOverridesJSON.defaultString + "x" }, storedWhenReported: true, reportsARepeat: true)
        case .dictationKeyCode:
            Row(key: .dictationKeyCode, write: { $0.dictationKeyCode = SettingKey.dictationKeyCode.defaultInt + 1 }, storedWhenReported: true, reportsARepeat: false)
        case .dictationKeyModifiers:
            Row(key: .dictationKeyModifiers, write: { $0.dictationKeyModifiers = SettingKey.dictationKeyModifiers.defaultInt + 1 }, storedWhenReported: true, reportsARepeat: false)
        case .dictationMouseButton:
            Row(key: .dictationMouseButton, write: { $0.dictationMouseButton = SettingKey.dictationMouseButton.defaultInt + 1 }, storedWhenReported: true, reportsARepeat: false)
        case .dictationCancelKeyCode:
            Row(key: .dictationCancelKeyCode, write: { $0.dictationCancelKeyCode = SettingKey.dictationCancelKeyCode.defaultInt + 1 }, storedWhenReported: true, reportsARepeat: false)
        case .dictationCancelKeyModifiers:
            Row(key: .dictationCancelKeyModifiers, write: { $0.dictationCancelKeyModifiers = SettingKey.dictationCancelKeyModifiers.defaultInt + 1 }, storedWhenReported: true, reportsARepeat: false)
        case .dictationEditKeyCode:
            Row(key: .dictationEditKeyCode, write: { $0.dictationEditKeyCode = SettingKey.dictationEditKeyCode.defaultInt + 1 }, storedWhenReported: true, reportsARepeat: false)
        case .dictationEditKeyModifiers:
            Row(key: .dictationEditKeyModifiers, write: { $0.dictationEditKeyModifiers = SettingKey.dictationEditKeyModifiers.defaultInt + 1 }, storedWhenReported: true, reportsARepeat: false)
        case .dictationQuestionKeyCode:
            Row(key: .dictationQuestionKeyCode, write: { $0.dictationQuestionKeyCode = SettingKey.dictationQuestionKeyCode.defaultInt + 1 }, storedWhenReported: true, reportsARepeat: false)
        case .dictationQuestionKeyModifiers:
            Row(key: .dictationQuestionKeyModifiers, write: { $0.dictationQuestionKeyModifiers = SettingKey.dictationQuestionKeyModifiers.defaultInt + 1 }, storedWhenReported: true, reportsARepeat: false)
        case .dictationTranslateKeyCode:
            Row(key: .dictationTranslateKeyCode, write: { $0.dictationTranslateKeyCode = SettingKey.dictationTranslateKeyCode.defaultInt + 1 }, storedWhenReported: true, reportsARepeat: false)
        case .dictationTranslateKeyModifiers:
            Row(key: .dictationTranslateKeyModifiers, write: { $0.dictationTranslateKeyModifiers = SettingKey.dictationTranslateKeyModifiers.defaultInt + 1 }, storedWhenReported: true, reportsARepeat: false)
        case .useStreaming:
            Row(key: .useStreaming, write: { $0.useStreaming = !SettingKey.useStreaming.defaultBool }, storedWhenReported: true, reportsARepeat: true)
        case .scratchpadKeepOnTop:
            Row(key: .scratchpadKeepOnTop, write: { $0.scratchpadKeepOnTop = !SettingKey.scratchpadKeepOnTop.defaultBool }, storedWhenReported: true, reportsARepeat: true)
        case .playbackRate:
            Row(key: .playbackRate, write: { $0.playbackRate = SettingKey.playbackRate.defaultDouble + 1 }, storedWhenReported: true, reportsARepeat: false)
        case .modelKeepLoaded:
            Row(key: .modelKeepLoaded, write: { $0.modelKeepLoadedRaw = SettingKey.modelKeepLoaded.defaultString + "x" }, storedWhenReported: true, reportsARepeat: false)
        case .liveComputeUnits:
            Row(key: .liveComputeUnits, write: { $0.liveComputeUnitsRaw = SettingKey.liveComputeUnits.defaultString + "x" }, storedWhenReported: true, reportsARepeat: false)
        case .librarySortOrder:
            Row(key: .librarySortOrder, write: { $0.librarySortOrder = .oldest }, storedWhenReported: true, reportsARepeat: true)
        case .transcriptDisplayModeChanged:
            Row(
                key: .transcriptDisplayMode, write: { $0.transcriptDisplayModeRaw = SettingKey.transcriptDisplayMode.defaultString + "x" },
                storedWhenReported: true, reportsARepeat: true,
                firstWriteReports: [.transcriptDisplayModeChanged, .transcriptDisplayMode], repeatWriteReports: [.transcriptDisplayMode]
            )
        case .transcriptDisplayMode:
            Row(
                key: .transcriptDisplayMode, write: { $0.transcriptDisplayModeRaw = SettingKey.transcriptDisplayMode.defaultString + "x" },
                storedWhenReported: true, reportsARepeat: true,
                firstWriteReports: [.transcriptDisplayModeChanged, .transcriptDisplayMode], repeatWriteReports: [.transcriptDisplayMode]
            )
        case .userPrivacyMode:
            Row(key: .userPrivacyMode, write: { $0.userPrivacyMode = !SettingKey.userPrivacyMode.defaultBool }, storedWhenReported: true, reportsARepeat: true)
        case .hidesPersonalDataOnline:
            Row(key: .hidesPersonalDataOnline, write: { $0.hidesPersonalDataOnline = !SettingKey.hidesPersonalDataOnline.defaultBool }, storedWhenReported: true, reportsARepeat: true)
        case .upcomingMeetingsFromCalendar:
            Row(key: .upcomingMeetingsFromCalendar, write: { $0.upcomingMeetingsFromCalendar = !SettingKey.upcomingMeetingsFromCalendar.defaultBool }, storedWhenReported: true, reportsARepeat: false)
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

        let firstReports = row.firstWriteReports ?? [change]
        let repeatReports = row.repeatWriteReports ?? (row.reportsARepeat ? [change] : [])
        #expect(reports.map(\.change) == firstReports)
        #expect(reports.map(\.stored) == Array(repeating: row.storedWhenReported, count: firstReports.count))
        #expect(defaults.object(forKey: row.key.rawValue) != nil)

        row.write(settings)

        #expect(reports.map(\.change) == firstReports + repeatReports)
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

    @Test("a read takes each value stored under its key")
    func readTakesStoredValues() throws {
        let defaults = temporaryDefaults()
        let labels = ["Intro", "Wrap-up"]
        defaults.set(true, forKey: SettingKey.serifTranscript.rawValue)
        defaults.set(120, forKey: SettingKey.maximumSegmentLength.rawValue)
        defaults.set("dark", forKey: SettingKey.appTheme.rawValue)
        defaults.set(try JSONEncoder().encode(labels), forKey: SettingKey.markerLabels.rawValue)
        let settings = UserSettings(defaults: defaults)

        settings.read()

        #expect(settings.serifTranscript)
        #expect(settings.maximumSegmentLength == 120)
        #expect(settings.appTheme == "dark")
        #expect(settings.markerLabels == labels)
    }

    @Test("a read-aloud rate off the list and a playback rate of 0 read as their defaults")
    func readRestoresUnusableRates() {
        let defaults = temporaryDefaults()
        let settings = UserSettings(defaults: defaults)
        settings.readAloudRate = 1.5
        settings.playbackRate = 2
        defaults.set(1.1, forKey: SettingKey.readAloudRate.rawValue)
        defaults.set(0.0, forKey: SettingKey.playbackRate.rawValue)

        settings.read()

        #expect(settings.readAloudRate == SettingKey.readAloudRate.defaultDouble)
        #expect(settings.playbackRate == SettingKey.playbackRate.defaultDouble)
    }

    @Test("a read reports a setting whose change reaches elsewhere")
    func readReports() {
        let defaults = temporaryDefaults()
        let settings = UserSettings(defaults: defaults)
        var reported: [UserSettings.Change] = []
        settings.reportChanges { reported.append($0) }

        settings.read()

        let titleReports = reported.filter { $0 == .showAITitles }
        #expect(titleReports.count == 1)
    }

    @Test("whoever chose about AI titles keeps the choice; nobody's choice is stored for them")
    func aiTitlesChoice() {
        let defaults = temporaryDefaults()
        let key = SettingKey.showAITitles.rawValue
        let settings = UserSettings(defaults: defaults)
        settings.read()
        #expect(settings.showAITitles == .unlessNamed)
        #expect(defaults.object(forKey: key) == nil)

        for (stored, choice) in [(true, AITitles.always), (false, .never)] {
            defaults.set(stored, forKey: key)
            settings.read()
            #expect(settings.showAITitles == choice)
            #expect(defaults.object(forKey: key) as? Bool == stored)
        }
        settings.showAITitles = .unlessNamed
        #expect(defaults.object(forKey: key) == nil)
    }

    @Test("with no handler registered a read stores the values and nothing else happens")
    func readWithoutHandlerIsHarmless() {
        let defaults = temporaryDefaults()
        defaults.set(!SettingKey.showAITitles.defaultBool, forKey: SettingKey.showAITitles.rawValue)
        let settings = UserSettings(defaults: defaults)

        settings.read()

        #expect(settings.showAITitles == .never)
        #expect(defaults.object(forKey: SettingKey.voiceRecognitionEnabled.rawValue) != nil)
    }
}
