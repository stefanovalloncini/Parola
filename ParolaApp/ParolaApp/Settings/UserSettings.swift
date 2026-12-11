import Foundation
import Observation
import ParolaCore
import SwiftUI

@MainActor
@Observable
final class UserSettings {
    enum Change: CaseIterable {
        case readAloudRate
        case learnsFromFixes
        case voiceRecognitionEnabled
        case sparkleAutomatic
        case liveCaptionsSource
        case liveCaptionsTranslateTarget
        case showAITitles
        case showAISummaries
        case appVisibilityMode
        case selectedModel
        case selectedLanguageRaw
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var changeHandler: (@MainActor (Change) -> Void)?

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func reportChanges(_ handler: @escaping @MainActor (Change) -> Void) {
        precondition(changeHandler == nil, "UserSettings takes one change handler")
        changeHandler = handler
    }

    private func report(_ change: Change, differs: Bool = true) {
        guard differs else { return }
        changeHandler?(change)
    }

    // MARK: - AI Services

    var userPrivacyMode: Bool = SettingKey.userPrivacyMode.defaultBool { didSet { defaults.set(userPrivacyMode, for: .userPrivacyMode) } }

    // MARK: - Words

    var dictationCorrectionsEnabled: Bool = SettingKey.dictationCorrectionsEnabled.defaultBool {
        didSet {
            defaults.set(dictationCorrectionsEnabled, for: .dictationCorrectionsEnabled)
        }
    }
    var learnsFromFixes: Bool = SettingKey.learnsFromFixes.defaultBool {
        didSet {
            defaults.set(learnsFromFixes, for: .learnsFromFixes)
            report(.learnsFromFixes)
        }
    }

    // MARK: - People

    var showMostUsedPeople: Bool = SettingKey.showMostUsedPeople.defaultBool { didSet { defaults.set(showMostUsedPeople, for: .showMostUsedPeople) } }
    var voiceRecognitionEnabled: Bool = SettingKey.voiceRecognitionEnabled.defaultBool {
        didSet {
            defaults.set(voiceRecognitionEnabled, for: .voiceRecognitionEnabled)
            report(.voiceRecognitionEnabled)
        }
    }

    // MARK: - Read Aloud

    var readAloudRate: Double = SettingKey.readAloudRate.defaultDouble {
        didSet {
            guard ReadAloudController.speeds.contains(readAloudRate) else {
                readAloudRate = 1
                return
            }
            defaults.set(readAloudRate, for: .readAloudRate)
            report(.readAloudRate)
        }
    }
    var readAloudVoices: [String: VoiceID] = [:] {
        didSet {
            guard readAloudVoices != oldValue else { return }
            if let json = ReadAloudVoices.encodeSaved(readAloudVoices) {
                defaults.set(json, for: .readAloudVoices)
            } else {
                defaults.removeObject(for: .readAloudVoices)
            }
        }
    }

    // MARK: - Customization

    var appTheme: String = SettingKey.appTheme.defaultString { didSet { defaults.set(appTheme, for: .appTheme) } }  // "system" | "light" | "dark"
    var monospacedTimestamps: Bool = SettingKey.monospacedTimestamps.defaultBool { didSet { defaults.set(monospacedTimestamps, for: .monospacedTimestamps) } }
    var serifTranscript: Bool = SettingKey.serifTranscript.defaultBool { didSet { defaults.set(serifTranscript, for: .serifTranscript) } }
    var showTranscriptTimestamps: Bool = SettingKey.showTranscriptTimestamps.defaultBool {
        didSet { defaults.set(showTranscriptTimestamps, for: .showTranscriptTimestamps) }
    }
    var showTimestampMilliseconds: Bool = SettingKey.showTimestampMilliseconds.defaultBool {
        didSet { defaults.set(showTimestampMilliseconds, for: .showTimestampMilliseconds) }
    }
    var transcriptTimestamps: TranscriptTimestamps {
        TranscriptTimestamps(shown: showTranscriptTimestamps, milliseconds: showTimestampMilliseconds)
    }

    var appAccentRaw: String = SettingKey.appAccentColor.defaultString { didSet { defaults.set(appAccentRaw, for: .appAccentColor) } }

    var appAccent: AppAccent {
        get { AppAccent(rawValue: appAccentRaw) ?? .defaultAccent }
        set { appAccentRaw = newValue.rawValue }
    }

    var themeIsCustom: Bool = SettingKey.themeIsCustom.defaultBool { didSet { defaults.set(themeIsCustom, for: .themeIsCustom) } }
    var themeCustomPaletteJSON: String = SettingKey.themeCustomPaletteJSON.defaultString { didSet { defaults.set(themeCustomPaletteJSON, for: .themeCustomPaletteJSON) } }

    var preferredColorScheme: ColorScheme? {
        switch appTheme {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    // MARK: - Live Captions

    /// The model Live Captions and a recording's live transcript run on; empty is Automatic.
    var liveTextModelRaw: String = SettingKey.liveTextModel.defaultString { didSet { defaults.set(liveTextModelRaw, for: .liveTextModel) } }

    var liveCaptionsSourceRaw: String = SettingKey.liveCaptionsSource.defaultString {
        didSet {
            defaults.set(liveCaptionsSourceRaw, for: .liveCaptionsSource)
            report(.liveCaptionsSource)
        }
    }

    var liveCaptionsTranslateTarget: String = SettingKey.liveCaptionsTranslateTarget.defaultString {
        didSet {
            defaults.set(liveCaptionsTranslateTarget, for: .liveCaptionsTranslateTarget)
            report(.liveCaptionsTranslateTarget)
        }
    }

    var liveCaptionsTranslation: CaptionTranslateTarget { CaptionTranslateTarget(setting: liveCaptionsTranslateTarget) }

    // MARK: - Updates

    var sparkleAutomatic: Bool = SettingKey.sparkleAutomatic.defaultBool {
        didSet { report(.sparkleAutomatic); defaults.set(sparkleAutomatic, for: .sparkleAutomatic) }
    }

    // MARK: - Automation

    var automationBridgeEnabled: Bool = SettingKey.automationBridgeEnabled.defaultBool { didSet { defaults.set(automationBridgeEnabled, for: .automationBridgeEnabled) } }

    // MARK: - General

    var karaokeHighlight: Bool = SettingKey.karaokeHighlight.defaultBool { didSet { defaults.set(karaokeHighlight, for: .karaokeHighlight) } }
    var seeksOnDoubleClick: Bool = SettingKey.seekOnDoubleClick.defaultBool { didSet { defaults.set(seeksOnDoubleClick, for: .seekOnDoubleClick) } }
    var generatesCardMetadata: Bool = SettingKey.generateCardMetadata.defaultBool { didSet { defaults.set(generatesCardMetadata, for: .generateCardMetadata) } }
    var showAITitles: Bool = SettingKey.showAITitles.defaultBool {
        didSet {
            defaults.set(showAITitles, for: .showAITitles)
            report(.showAITitles)
        }
    }
    var showAISummaries: Bool = SettingKey.showAISummaries.defaultBool {
        didSet {
            defaults.set(showAISummaries, for: .showAISummaries)
            report(.showAISummaries)
        }
    }
    var customTitlePrompt: String = SettingKey.customTitlePrompt.defaultString { didSet { defaults.set(customTitlePrompt, for: .customTitlePrompt) } }
    var customSummaryPrompt: String = SettingKey.customSummaryPrompt.defaultString { didSet { defaults.set(customSummaryPrompt, for: .customSummaryPrompt) } }
    var appVisibilityModeRaw: String = SettingKey.appVisibilityMode.defaultString {
        didSet {
            defaults.set(appVisibilityModeRaw, for: .appVisibilityMode)
            report(.appVisibilityMode)
        }
    }
    var appVisibilityMode: AppVisibilityMode {
        get { AppVisibilityMode(rawValue: appVisibilityModeRaw) ?? .dockAndMenuBar }
        set { appVisibilityModeRaw = newValue.rawValue }
    }
    var playSoundWhenFinished: Bool = SettingKey.playSoundWhenFinished.defaultBool { didSet { defaults.set(playSoundWhenFinished, for: .playSoundWhenFinished) } }
    var notifyWhenFinished: Bool = SettingKey.notifyWhenFinished.defaultBool { didSet { defaults.set(notifyWhenFinished, for: .notifyWhenFinished) } }
    var notifyWhenFinishedMinutes: Int = SettingKey.notifyWhenFinishedMinutes.defaultInt { didSet { defaults.set(notifyWhenFinishedMinutes, for: .notifyWhenFinishedMinutes) } }
    nonisolated static let notifyMinuteChoices = [0, 1, 5, 15, 30]
    var duplicateImportPolicyRaw: String = SettingKey.duplicateImportPolicy.defaultString {
        didSet { defaults.set(duplicateImportPolicyRaw, for: .duplicateImportPolicy) }
    }
    var duplicateImportPolicy: DuplicateImportPolicy {
        get { DuplicateImportPolicy(rawValue: duplicateImportPolicyRaw) ?? .alwaysAsk }
        set { duplicateImportPolicyRaw = newValue.rawValue }
    }
    var severalFilesPolicyRaw: String = SettingKey.severalFilesPolicy.defaultString {
        didSet { defaults.set(severalFilesPolicyRaw, for: .severalFilesPolicy) }
    }
    var severalFilesPolicy: SeveralFilesPolicy {
        get { SeveralFilesPolicy(rawValue: severalFilesPolicyRaw) ?? .addToQueue }
        set { severalFilesPolicyRaw = newValue.rawValue }
    }
    /// On: a new transcript's audio is deleted a day after it lands. Its switch sets it through `setRemovesTranscribedAudio(_:)`, which asks first.
    var removesTranscribedAudio: Bool = SettingKey.removesTranscribedAudio.defaultBool {
        didSet { defaults.set(removesTranscribedAudio, for: .removesTranscribedAudio) }
    }
    var openEntriesInNewWindow: Bool = SettingKey.openEntriesInNewWindow.defaultBool {
        didSet { defaults.set(openEntriesInNewWindow, for: .openEntriesInNewWindow) }
    }

    // MARK: - Transcription Defaults

    var wordTimestamps: Bool = SettingKey.wordTimestamps.defaultBool { didSet { defaults.set(wordTimestamps, for: .wordTimestamps) } }
    var initialPrompt: String = SettingKey.initialPrompt.defaultString { didSet { defaults.set(initialPrompt, for: .initialPrompt) } }
    var diarize: Bool = SettingKey.diarize.defaultBool { didSet { defaults.set(diarize, for: .diarize) } }
    /// "on", "off", or empty to follow `diarize`: one per kind of recording.
    var diarizeFilesRaw: String = SettingKey.diarizeFiles.defaultString { didSet { defaults.set(diarizeFilesRaw, for: .diarizeFiles) } }
    var diarizeMicrophoneRaw: String = SettingKey.diarizeMicrophone.defaultString {
        didSet { defaults.set(diarizeMicrophoneRaw, for: .diarizeMicrophone) }
    }
    var diarizeSystemAudioRaw: String = SettingKey.diarizeSystemAudio.defaultString {
        didSet { defaults.set(diarizeSystemAudioRaw, for: .diarizeSystemAudio) }
    }
    var removeHesitations: Bool = SettingKey.removeHesitations.defaultBool { didSet { defaults.set(removeHesitations, for: .removeHesitations) } }
    var whisperChunksAtPauses: Bool = SettingKey.whisperChunksAtPauses.defaultBool {
        didSet { defaults.set(whisperChunksAtPauses, for: .whisperChunksAtPauses) }
    }
    var whisperTemperature: Double = SettingKey.whisperTemperature.defaultDouble {
        didSet { defaults.set(whisperTemperature, for: .whisperTemperature) }
    }
    var whisperSamplingCandidates: Int = SettingKey.whisperSamplingCandidates.defaultInt {
        didSet { defaults.set(whisperSamplingCandidates, for: .whisperSamplingCandidates) }
    }
    /// The AI service files opened or dropped by hand are sent to, by its id; empty keeps them on this Mac.
    var cloudTranscriptionServiceRaw: String = SettingKey.cloudTranscriptionService.defaultString {
        didSet { defaults.set(cloudTranscriptionServiceRaw, for: .cloudTranscriptionService) }
    }
    var joinsSentences: Bool = SettingKey.joinSentences.defaultBool { didSet { defaults.set(joinsSentences, for: .joinSentences) } }
    var removesRepeatedLines: Bool = SettingKey.removeRepeatedLines.defaultBool { didSet { defaults.set(removesRepeatedLines, for: .removeRepeatedLines) } }
    var removesLeadingDashes: Bool = SettingKey.removeLeadingDashes.defaultBool { didSet { defaults.set(removesLeadingDashes, for: .removeLeadingDashes) } }
    /// In characters; 0 leaves segments as long as the model made them.
    var maximumSegmentLength: Int = SettingKey.maximumSegmentLength.defaultInt { didSet { defaults.set(maximumSegmentLength, for: .maximumSegmentLength) } }
    nonisolated static let segmentLengthChoices = [0, 40, 80, 120, 200]
    /// Diarizer speaker-count hint; 0 means auto-detect and threads nil into the options.
    var expectedSpeakersRaw: Int = SettingKey.expectedSpeakersRaw.defaultInt { didSet { defaults.set(expectedSpeakersRaw, for: .expectedSpeakersRaw) } }
    var pausePlayerOnAppHidden: Bool = SettingKey.pausePlayerOnAppHidden.defaultBool { didSet { defaults.set(pausePlayerOnAppHidden, for: .pausePlayerOnAppHidden) } }
    var selectedModel: String = ModelCatalog.defaultModelID() {
        didSet {
            defaults.set(selectedModel, for: .selectedModel)
            report(.selectedModel)
        }
    }
    var selectedLanguageRaw: String = SettingKey.selectedLanguageRaw.defaultString {
        didSet {
            defaults.set(selectedLanguageRaw, for: .selectedLanguageRaw)
            report(.selectedLanguageRaw)
        }
    }
    var selectedLanguage: String? {
        get { selectedLanguageRaw.isEmpty ? nil : selectedLanguageRaw }
        set { selectedLanguageRaw = newValue ?? "" }
    }

    // MARK: - Translation

    var translate: Bool = SettingKey.translate.defaultBool { didSet { defaults.set(translate, for: .translate) } }
    var translationSideBySide: Bool = SettingKey.translationSideBySide.defaultBool { didSet { defaults.set(translationSideBySide, for: .translationSideBySide) } }
    var autoTranslate: Bool = SettingKey.autoTranslate.defaultBool { didSet { defaults.set(autoTranslate, for: .autoTranslate) } }
    var autoTranslateTarget: String = SettingKey.autoTranslateTarget.defaultString {
        didSet { defaults.set(autoTranslateTarget, for: .autoTranslateTarget) }
    }
    var autoTranslateTakesRaw: String = SettingKey.autoTranslateTakes.defaultString {
        didSet { defaults.set(autoTranslateTakesRaw, for: .autoTranslateTakes) }
    }
    var autoTranslateEngineRaw: String = SettingKey.autoTranslateEngine.defaultString {
        didSet { defaults.set(autoTranslateEngineRaw, for: .autoTranslateEngine) }
    }
    var autoTranslateRulesJSON: String = SettingKey.autoTranslateRules.defaultString {
        didSet { defaults.set(autoTranslateRulesJSON, for: .autoTranslateRules) }
    }
    var autoTranslateTakes: Set<AutoTranslateTake> {
        get { AutoTranslateTake.parse(autoTranslateTakesRaw) }
        set { autoTranslateTakesRaw = AutoTranslateTake.raw(newValue) }
    }

    var autoTranslateEngine: AutoTranslateEngine {
        get { AutoTranslateEngine(rawValue: autoTranslateEngineRaw) ?? .apple }
        set { autoTranslateEngineRaw = newValue.rawValue }
    }

    var autoTranslateRules: [AutoTranslateRule] {
        get { AutoTranslateRule.parse(autoTranslateRulesJSON) }
        set { autoTranslateRulesJSON = AutoTranslateRule.json(newValue) }
    }
}
