import Foundation
import Observation
import ParolaCore
import ParolaDictation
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
        case dictationHistoryEnabled
        case dictationHistoryRetentionRaw
        case dictationHistoryKeepsAudio
        case dictationEnabled
        case dictationModeRaw
        case dictationModel
        case dictationIndicatorStyleRaw
        case dictationPerAppOverridesJSON
        case dictationKeyCode
        case dictationKeyModifiers
        case dictationMouseButton
        case dictationCancelKeyCode
        case dictationCancelKeyModifiers
        case dictationEditKeyCode
        case dictationEditKeyModifiers
        case dictationQuestionKeyCode
        case dictationQuestionKeyModifiers
        case dictationTranslateKeyCode
        case dictationTranslateKeyModifiers
        case useStreaming
        case scratchpadKeepOnTop
        case playbackRate
        case modelKeepLoaded
        case liveComputeUnits
        case librarySortOrder
        case transcriptDisplayModeChanged
        case transcriptDisplayMode
        case upcomingMeetingsFromCalendar
        case userPrivacyMode
        case hidesPersonalDataOnline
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

    func read() {
        self.dictationEnabled = defaults.bool(.dictationEnabled)
        self.dictationModeRaw = defaults.string(.dictationModeRaw)
        self.dictationModelRaw = defaults.string(.dictationModel)
        self.dictationKeyCode = defaults.int(.dictationKeyCode)
        self.dictationKeyModifiers = defaults.int(.dictationKeyModifiers)
        self.dictationMouseButton = defaults.int(.dictationMouseButton)
        self.dictationCancelKeyCode = defaults.int(.dictationCancelKeyCode)
        self.dictationCancelKeyModifiers = defaults.int(.dictationCancelKeyModifiers)
        self.dictationEditKeyCode = defaults.int(.dictationEditKeyCode)
        self.dictationEditKeyModifiers = defaults.int(.dictationEditKeyModifiers)
        self.dictationQuestionKeyCode = defaults.int(.dictationQuestionKeyCode)
        self.dictationQuestionKeyModifiers = defaults.int(.dictationQuestionKeyModifiers)
        self.dictationTranslateKeyCode = defaults.int(.dictationTranslateKeyCode)
        self.dictationTranslateKeyModifiers = defaults.int(.dictationTranslateKeyModifiers)
        self.dictationTranslateTarget = defaults.string(.dictationTranslateTarget)
        self.dictationIndicatorStyleRaw = defaults.string(.dictationIndicatorStyleRaw)
        self.dictationCleanupPromptID = defaults.string(.dictationCleanupPromptID)
        self.dictationPerAppOverridesJSON = defaults.string(.dictationPerAppOverridesJSON)
        self.transcriptDisplayModeRaw = defaults.string(.transcriptDisplayMode)
        self.useStreaming = defaults.bool(.useStreaming)
        self.wordTimestamps = defaults.bool(.wordTimestamps)
        self.karaokeHighlight = defaults.bool(.karaokeHighlight)
        self.seeksOnDoubleClick = defaults.bool(.seekOnDoubleClick)
        let storedRate = defaults.double(.readAloudRate)
        self.readAloudRate = ReadAloudController.speeds.contains(storedRate) ? storedRate : SettingKey.readAloudRate.defaultDouble
        self.readAloudVoices = ReadAloudVoices.decodeSaved(defaults.string(forKey: SettingKey.readAloudVoices.rawValue))
        self.initialPrompt = defaults.string(.initialPrompt)
        self.diarize = defaults.bool(.diarize)
        self.diarizeFilesRaw = defaults.string(.diarizeFiles)
        self.diarizeMicrophoneRaw = defaults.string(.diarizeMicrophone)
        self.diarizeSystemAudioRaw = defaults.string(.diarizeSystemAudio)
        self.removeHesitations = defaults.bool(.removeHesitations)
        self.whisperChunksAtPauses = defaults.bool(.whisperChunksAtPauses)
        self.whisperTemperature = defaults.double(.whisperTemperature)
        self.whisperSamplingCandidates = defaults.int(.whisperSamplingCandidates)
        self.cloudTranscriptionServiceRaw = defaults.string(.cloudTranscriptionService)
        self.joinsSentences = defaults.bool(.joinSentences)
        self.removesRepeatedLines = defaults.bool(.removeRepeatedLines)
        self.removesLeadingDashes = defaults.bool(.removeLeadingDashes)
        self.maximumSegmentLength = defaults.int(.maximumSegmentLength)
        self.expectedSpeakersRaw = defaults.int(.expectedSpeakersRaw)
        self.generatesCardMetadata = defaults.bool(.generateCardMetadata)
        self.showAITitles = Self.storedAITitles(in: defaults)
        self.showAISummaries = defaults.bool(.showAISummaries)
        self.customTitlePrompt = defaults.string(.customTitlePrompt)
        self.customSummaryPrompt = defaults.string(.customSummaryPrompt)
        self.summaryOptions = defaults.readJSON(SummaryOptions.self, for: .summaryOptions) ?? .default
        self.autostartSummary = defaults.bool(.autostartSummary)
        self.meetingAutoRecord = defaults.bool(.meetingAutoRecord)
        self.meetingAutoStop = defaults.bool(.meetingAutoStop)
        self.meetingCaptureAppOnly = defaults.bool(.meetingCaptureAppOnly)
        self.meetingRecordsMicrophone = defaults.bool(.meetingRecordsMicrophone)
        self.meetingLiveTranscript = defaults.bool(.meetingLiveTranscript)
        self.meetingTitlesFromCalendar = defaults.bool(.meetingTitlesFromCalendar)
        self.meetingSpeakersFromCalendar = defaults.bool(.meetingSpeakersFromCalendar)
        self.upcomingMeetingsFromCalendar = defaults.bool(.upcomingMeetingsFromCalendar)
        self.liveTranscriptPanelClosed = defaults.bool(.liveTranscriptPanelClosed)
        self.liveTranscriptKeepOnTop = defaults.bool(.liveTranscriptKeepOnTop)
        self.scratchpadKeepOnTop = defaults.bool(.scratchpadKeepOnTop)
        self.liveTextModelRaw = defaults.string(.liveTextModel)
        self.subtitleFPS = defaults.double(.subtitleFPS)
        self.subtitleCaptionLengthRaw = defaults.string(.subtitleCaptionLength)
        self.transcriptTextSizeStep = Self.storedTextSizeStep(in: defaults)
        self.showSubtitleQC = defaults.bool(.showSubtitleQC)
        self.hidesVideo = defaults.bool(.hidesVideo)
        self.translationSideBySide = defaults.bool(.translationSideBySide)
        self.autoTranslate = defaults.bool(.autoTranslate)
        self.autoTranslateTarget = defaults.string(.autoTranslateTarget)
        self.autoTranslateTakesRaw = defaults.string(.autoTranslateTakes)
        self.autoTranslateEngineRaw = defaults.string(.autoTranslateEngine)
        self.autoTranslateRulesJSON = defaults.string(.autoTranslateRules)
        self.skipSilences = defaults.bool(.skipSilences)
        let storedPlaybackRate = defaults.double(.playbackRate)
        self.playbackRate = storedPlaybackRate > 0 ? storedPlaybackRate : SettingKey.playbackRate.defaultDouble
        self.pausePlayerOnAppHidden = defaults.bool(.pausePlayerOnAppHidden)
        self.markdownTimestamps = defaults.bool(.markdownTimestamps)
        self.txtExportTimestamps = defaults.bool(.txtExportTimestamps)
        self.burnFontSizeRaw = defaults.string(.burnFontSize)
        self.burnTextColorRaw = defaults.string(.burnTextColor)
        self.burnOutline = defaults.bool(.burnOutline)
        self.htmlExportThemeRaw = defaults.string(.htmlExportTheme)
        self.hidesPersonalData = defaults.bool(.hidesPersonalData)
        self.personalDataLeftKindsRaw = defaults.string(.personalDataLeftKinds)
        self.personalDataWords = defaults.string(.personalDataWords)
        self.autoExportFolder = defaults.readJSON(AutoExportFolder.self, for: .autoExportFolder)
        self.autoExportRecording = defaults.bool(.autoExportRecording)
        self.autoExportSummary = defaults.bool(.autoExportSummary)
        self.autoExportDocument = defaults.bool(.autoExportDocument)
        self.dictationHudOpacity = defaults.double(.dictationHudOpacity)
        self.lastFindQuery = defaults.string(.lastFindQuery)
        self.userPrivacyMode = defaults.bool(.userPrivacyMode)
        self.hidesPersonalDataOnline = defaults.bool(.hidesPersonalDataOnline)
        self.pinnedModel = defaults.string(.pinnedModel)
        self.modelKeepLoadedRaw = defaults.string(.modelKeepLoaded)
        self.liveComputeUnitsRaw = defaults.string(.liveComputeUnits)
        self.mainWindowAlwaysOnTop = defaults.bool(.mainWindowAlwaysOnTop)
        self.recentFilesRaw = defaults.string(.recentFiles)
        self.micHotkeyKeyCode = defaults.int(.micHotkeyKeyCode)
        self.micHotkeyModifiers = defaults.int(.micHotkeyModifiers)
        self.micHotkeyEnabled = defaults.bool(.micHotkeyEnabled)
        self.captionsHotkeyKeyCode = defaults.int(.captionsHotkeyKeyCode)
        self.captionsHotkeyModifiers = defaults.int(.captionsHotkeyModifiers)
        self.captionsHotkeyEnabled = defaults.bool(.captionsHotkeyEnabled)
        self.scratchpadHotkeyKeyCode = defaults.int(.scratchpadHotkeyKeyCode)
        self.scratchpadHotkeyModifiers = defaults.int(.scratchpadHotkeyModifiers)
        self.scratchpadHotkeyEnabled = defaults.bool(.scratchpadHotkeyEnabled)
        self.pauseHotkeyKeyCode = defaults.int(.pauseHotkeyKeyCode)
        self.pauseHotkeyModifiers = defaults.int(.pauseHotkeyModifiers)
        self.pauseHotkeyEnabled = defaults.bool(.pauseHotkeyEnabled)
        self.markerHotkeyKeyCode = defaults.int(.markerHotkeyKeyCode)
        self.markerHotkeyModifiers = defaults.int(.markerHotkeyModifiers)
        self.markerHotkeyEnabled = defaults.bool(.markerHotkeyEnabled)
        self.muteHotkeyKeyCode = defaults.int(.muteHotkeyKeyCode)
        self.muteHotkeyModifiers = defaults.int(.muteHotkeyModifiers)
        self.muteHotkeyEnabled = defaults.bool(.muteHotkeyEnabled)
        self.dictationStripSelfCorrections = defaults.bool(.dictationStripSelfCorrections)
        self.dictationSpokenPunctuationRaw = defaults.string(.dictationSpokenPunctuation)
        self.dictationCorrectionsEnabled = defaults.bool(.dictationCorrectionsEnabled)
        self.learnsFromFixes = defaults.bool(.learnsFromFixes)
        self.dictationPasteDelayMs = defaults.int(.dictationPasteDelayMs)
        self.dictationMatchesKeyboardLanguage = defaults.bool(.dictationMatchesKeyboardLanguage)
        self.dictationSounds = defaults.bool(.dictationSounds)
        self.dictationPressesReturn = defaults.bool(.dictationPressesReturn)
        self.dictationEndWordSends = defaults.bool(.dictationEndWordSends)
        self.dictationContextSelection = defaults.bool(.dictationContextSelection)
        self.dictationContextClipboard = defaults.bool(.dictationContextClipboard)
        self.dictationContextScreen = defaults.bool(.dictationContextScreen)
        self.dictationContextField = defaults.bool(.dictationContextField)
        self.dictationContextFieldOnline = defaults.bool(.dictationContextFieldOnline)
        self.dictationHistoryEnabled = defaults.bool(.dictationHistoryEnabled)
        self.dictationHistoryRetentionRaw = defaults.string(.dictationHistoryRetentionRaw)
        self.dictationHistoryKeepsAudio = defaults.bool(.dictationHistoryKeepsAudio)
        self.recordingMaxMinutes = defaults.int(.recordingMaxMinutes)
        let visibility = AppVisibilityMode.stored(in: defaults)
        defaults.set(visibility.rawValue, for: .appVisibilityMode)
        // The old toggle has had its say; leaving it behind would let it out-vote a later reset.
        defaults.removeObject(forKey: "showMenuBarExtra")
        self.appVisibilityModeRaw = visibility.rawValue
        self.playSoundWhenFinished = defaults.bool(.playSoundWhenFinished)
        self.notifyWhenFinished = defaults.bool(.notifyWhenFinished)
        self.notifyWhenFinishedMinutes = defaults.int(.notifyWhenFinishedMinutes)
        self.duplicateImportPolicyRaw = defaults.string(.duplicateImportPolicy)
        self.severalFilesPolicyRaw = defaults.string(.severalFilesPolicy)
        self.removesTranscribedAudio = defaults.bool(.removesTranscribedAudio)
        let retention = defaults.int(.audioRetentionDays)
        self.audioRetentionDays = AudioRetention.dayChoices.contains(retention) ? retention : SettingKey.audioRetentionDays.defaultInt
        self.recordingCountInSeconds = defaults.int(.recordingCountInSeconds)
        self.recordingStopActionRaw = defaults.string(.recordingStopAction)
        self.autoMuteWhileRecording = defaults.bool(.autoMuteWhileRecording)
        self.autoPauseMediaWhileRecording = defaults.bool(.autoPauseMediaWhileRecording)
        self.showRecordingStatusItem = defaults.bool(.showRecordingStatusItem)
        self.showRecordingPill = defaults.bool(.showRecordingPill)
        self.markerLabels = defaults.readJSON([String].self, for: .markerLabels) ?? MarkerLabels.defaults()
        self.inputDeviceOrder = Self.inputOrder(
            saved: defaults.readJSON([PreferredMicrophone].self, for: .inputDeviceOrder) ?? [], firstUID: defaults.string(.inputDeviceUID)
        )
        self.selectedModel = defaults.string(forKey: SettingKey.selectedModel.rawValue) ?? ModelCatalog.defaultModelID()
        self.selectedLanguageRaw = defaults.string(.selectedLanguageRaw)
        self.translate = defaults.bool(.translate)
        self.appTheme = defaults.string(.appTheme)
        self.monospacedTimestamps = defaults.bool(.monospacedTimestamps)
        self.serifTranscript = defaults.bool(.serifTranscript)
        self.showTranscriptTimestamps = defaults.bool(.showTranscriptTimestamps)
        self.showTimestampMilliseconds = defaults.bool(.showTimestampMilliseconds)
        self.appAccentRaw = Self.migratedAccentRaw(from: defaults)
        self.themeIsCustom = defaults.bool(.themeIsCustom)
        self.themeCustomPaletteJSON = defaults.string(.themeCustomPaletteJSON)
        self.automationBridgeEnabled = defaults.bool(.automationBridgeEnabled)
        self.keepsToolTranscripts = defaults.bool(.keepsToolTranscripts)
        self.sparkleAutomatic = defaults.bool(.sparkleAutomatic)
        self.liveCaptionsTranslateTarget = CaptionTranslateTarget.migrated(from: defaults)
        self.liveCaptionsSourceRaw = CaptionSource(setting: defaults.string(.liveCaptionsSource)).setting
        self.showMostUsedPeople = defaults.bool(.showMostUsedPeople)
        self.voiceRecognitionEnabled = defaults.bool(.voiceRecognitionEnabled)
        self.suggestsSpeakerNames = defaults.bool(.suggestSpeakerNames)
        self.openEntriesInNewWindow = defaults.bool(.openEntriesInNewWindow)
        self.libraryGroupsByDate = defaults.bool(.libraryGroupsByDate)
        self.librarySortOrder = LibrarySortOrder(rawValue: defaults.string(.librarySortOrder)) ?? .newest
        self.libraryLayout = LibraryLayout(rawValue: defaults.string(.libraryLayout)) ?? .list
        self.lastRecordSource = AppModel.RecordSource(rawValue: defaults.string(.lastRecordSource)) ?? .microphone
        self.queueSaveToFolder = UUID(uuidString: defaults.string(.queueSaveToFolder))
    }

    /// Every pre-Sage install wrote "slate" back on each launch, so nil-means-unset would never surface Sage; migrates that one value once, behind a flag a later explicit pick of Slate won't retrigger.
    private static func migratedAccentRaw(from defaults: UserDefaults) -> String {
        let migrationKey = "didMigrateSlateAccentToSage"
        guard !defaults.bool(forKey: migrationKey) else {
            return defaults.string(.appAccentColor)
        }
        defaults.set(true, forKey: migrationKey)
        guard defaults.string(forKey: SettingKey.appAccentColor.rawValue) == ThemePreset.slate.rawValue else {
            return defaults.string(.appAccentColor)
        }
        defaults.set(ThemePreset.sage.rawValue, for: .appAccentColor)
        return ThemePreset.sage.rawValue
    }

    /// Whoever had Compact Text on lands on Small; the old switch goes once it has been read.
    private static func storedTextSizeStep(in defaults: UserDefaults) -> Int {
        let legacyKey = "transcriptCompact"
        guard defaults.object(forKey: legacyKey) != nil else {
            return TranscriptTextStep.clamped(defaults.int(.transcriptTextSizeStep))
        }
        defer { defaults.removeObject(forKey: legacyKey) }
        if defaults.object(forKey: SettingKey.transcriptTextSizeStep.rawValue) == nil, defaults.bool(forKey: legacyKey) {
            return TranscriptTextSize.small.step
        }
        return TranscriptTextStep.clamped(defaults.int(.transcriptTextSizeStep))
    }

    /// The saved list, with the first choice an older build saved put back on top, or emptied when that build chose System Default.
    private nonisolated static func inputOrder(saved: [PreferredMicrophone], firstUID: String) -> [PreferredMicrophone] {
        guard !firstUID.isEmpty else { return [] }
        guard saved.first?.uid != firstUID else { return saved }
        let name = saved.first { $0.uid == firstUID }?.name ?? ""
        return [PreferredMicrophone(uid: firstUID, name: name)] + saved.filter { $0.uid != firstUID }
    }

    // MARK: - AI Services

    var userPrivacyMode: Bool = SettingKey.userPrivacyMode.defaultBool {
        didSet {
            defaults.set(userPrivacyMode, for: .userPrivacyMode)
            report(.userPrivacyMode)
        }
    }

    // MARK: - Personal data

    /// In everything that leaves the app as text: exports, copies, shares, prints and sends.
    var hidesPersonalData: Bool = SettingKey.hidesPersonalData.defaultBool { didSet { defaults.set(hidesPersonalData, for: .hidesPersonalData) } }
    /// The kinds left visible rather than the ones hidden, so a kind a later version finds starts hidden.
    var personalDataLeftKindsRaw: String = SettingKey.personalDataLeftKinds.defaultString {
        didSet { defaults.set(personalDataLeftKindsRaw, for: .personalDataLeftKinds) }
    }
    /// The words always hidden, as typed.
    var personalDataWords: String = SettingKey.personalDataWords.defaultString { didSet { defaults.set(personalDataWords, for: .personalDataWords) } }
    /// In what goes to an online AI service, whose answer gets the words back on this Mac.
    var hidesPersonalDataOnline: Bool = SettingKey.hidesPersonalDataOnline.defaultBool {
        didSet {
            defaults.set(hidesPersonalDataOnline, for: .hidesPersonalDataOnline)
            report(.hidesPersonalDataOnline)
        }
    }

    var personalDataLeftKinds: Set<PersonalDataKind> {
        get { Set(personalDataLeftKindsRaw.split(separator: ",").compactMap { PersonalDataKind(rawValue: String($0)) }) }
        set { personalDataLeftKindsRaw = PersonalDataKind.choices.filter(newValue.contains).map(\.rawValue).joined(separator: ",") }
    }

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
    /// Governs only the run on its own after a transcript lands; Suggest Names always works.
    var suggestsSpeakerNames: Bool = SettingKey.suggestSpeakerNames.defaultBool {
        didSet { defaults.set(suggestsSpeakerNames, for: .suggestSpeakerNames) }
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
    var keepsToolTranscripts: Bool = SettingKey.keepsToolTranscripts.defaultBool { didSet { defaults.set(keepsToolTranscripts, for: .keepsToolTranscripts) } }

    // MARK: - General

    var karaokeHighlight: Bool = SettingKey.karaokeHighlight.defaultBool { didSet { defaults.set(karaokeHighlight, for: .karaokeHighlight) } }
    var seeksOnDoubleClick: Bool = SettingKey.seekOnDoubleClick.defaultBool { didSet { defaults.set(seeksOnDoubleClick, for: .seekOnDoubleClick) } }
    var generatesCardMetadata: Bool = SettingKey.generateCardMetadata.defaultBool { didSet { defaults.set(generatesCardMetadata, for: .generateCardMetadata) } }
    /// Stored as yes or no; nothing stored is `unlessNamed`, so whoever chose before keeps what they chose.
    var showAITitles: AITitles = .unlessNamed {
        didSet {
            if showAITitles == .unlessNamed { defaults.removeObject(for: .showAITitles) } else { defaults.set(showAITitles == .always, for: .showAITitles) }
            report(.showAITitles)
        }
    }

    private static func storedAITitles(in defaults: UserDefaults) -> AITitles {
        guard defaults.object(forKey: SettingKey.showAITitles.rawValue) != nil else { return .unlessNamed }
        return defaults.bool(.showAITitles) ? .always : .never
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
    /// The days after which audio is deleted, 0 for never. Nothing goes by this number alone: `AudioRetentionController.days` holds the days the person agreed to.
    var audioRetentionDays: Int = SettingKey.audioRetentionDays.defaultInt {
        didSet { defaults.set(audioRetentionDays, for: .audioRetentionDays) }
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
    private var selectedLanguageRaw: String = SettingKey.selectedLanguageRaw.defaultString {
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

    // MARK: - Dictation

    var dictationHudOpacity: Double = SettingKey.dictationHudOpacity.defaultDouble { didSet { defaults.set(dictationHudOpacity, for: .dictationHudOpacity) } }
    var dictationStripSelfCorrections: Bool = SettingKey.dictationStripSelfCorrections.defaultBool {
        didSet {
            defaults.set(dictationStripSelfCorrections, for: .dictationStripSelfCorrections)
        }
    }
    /// "on", "off", or empty for each style's own default.
    var dictationSpokenPunctuationRaw: String = SettingKey.dictationSpokenPunctuation.defaultString {
        didSet {
            defaults.set(dictationSpokenPunctuationRaw, for: .dictationSpokenPunctuation)
        }
    }
    /// Nil until the user flips the switch: clean-up styles then keep spoken punctuation and Voice goes without.
    var dictationSpokenPunctuation: Bool? {
        get {
            switch dictationSpokenPunctuationRaw {
            case "on": true
            case "off": false
            default: nil
            }
        }
        set { dictationSpokenPunctuationRaw = newValue.map { $0 ? "on" : "off" } ?? "" }
    }
    var dictationPasteDelayMs: Int = SettingKey.dictationPasteDelayMs.defaultInt {
        didSet {
            defaults.set(dictationPasteDelayMs, for: .dictationPasteDelayMs)
        }
    }
    var dictationMatchesKeyboardLanguage: Bool = SettingKey.dictationMatchesKeyboardLanguage.defaultBool {
        didSet {
            defaults.set(dictationMatchesKeyboardLanguage, for: .dictationMatchesKeyboardLanguage)
        }
    }
    var dictationSounds: Bool = SettingKey.dictationSounds.defaultBool {
        didSet {
            defaults.set(dictationSounds, for: .dictationSounds)
        }
    }
    var dictationPressesReturn: Bool = SettingKey.dictationPressesReturn.defaultBool {
        didSet {
            defaults.set(dictationPressesReturn, for: .dictationPressesReturn)
        }
    }
    var dictationEndWordSends: Bool = SettingKey.dictationEndWordSends.defaultBool {
        didSet {
            defaults.set(dictationEndWordSends, for: .dictationEndWordSends)
        }
    }
    var dictationContextSelection: Bool = SettingKey.dictationContextSelection.defaultBool {
        didSet {
            defaults.set(dictationContextSelection, for: .dictationContextSelection)
        }
    }
    var dictationContextClipboard: Bool = SettingKey.dictationContextClipboard.defaultBool {
        didSet {
            defaults.set(dictationContextClipboard, for: .dictationContextClipboard)
        }
    }
    var dictationContextScreen: Bool = SettingKey.dictationContextScreen.defaultBool {
        didSet {
            defaults.set(dictationContextScreen, for: .dictationContextScreen)
        }
    }
    var dictationContextField: Bool = SettingKey.dictationContextField.defaultBool {
        didSet {
            defaults.set(dictationContextField, for: .dictationContextField)
        }
    }
    var dictationContextFieldOnline: Bool = SettingKey.dictationContextFieldOnline.defaultBool {
        didSet {
            defaults.set(dictationContextFieldOnline, for: .dictationContextFieldOnline)
        }
    }
    var dictationHistoryEnabled: Bool = SettingKey.dictationHistoryEnabled.defaultBool {
        didSet {
            defaults.set(dictationHistoryEnabled, for: .dictationHistoryEnabled)
            report(.dictationHistoryEnabled, differs: oldValue != dictationHistoryEnabled)
        }
    }
    var dictationHistoryRetentionRaw: String = SettingKey.dictationHistoryRetentionRaw.defaultString {
        didSet {
            defaults.set(dictationHistoryRetentionRaw, for: .dictationHistoryRetentionRaw)
            report(.dictationHistoryRetentionRaw, differs: oldValue != dictationHistoryRetentionRaw)
        }
    }
    var dictationHistoryRetention: DictationHistoryRetention {
        get { DictationHistoryRetention(rawValue: dictationHistoryRetentionRaw) ?? .thirtyDays }
        set { dictationHistoryRetentionRaw = newValue.rawValue }
    }
    var dictationHistoryKeepsAudio: Bool = SettingKey.dictationHistoryKeepsAudio.defaultBool {
        didSet {
            defaults.set(dictationHistoryKeepsAudio, for: .dictationHistoryKeepsAudio)
            report(.dictationHistoryKeepsAudio, differs: oldValue != dictationHistoryKeepsAudio)
        }
    }
    var dictationEnabled: Bool = SettingKey.dictationEnabled.defaultBool {
        didSet {
            defaults.set(dictationEnabled, for: .dictationEnabled)
            report(.dictationEnabled)
        }
    }
    var dictationModeRaw: String = SettingKey.dictationModeRaw.defaultString {
        didSet {
            defaults.set(dictationModeRaw, for: .dictationModeRaw)
            report(.dictationModeRaw)
        }
    }
    var dictationModelRaw: String = SettingKey.dictationModel.defaultString {
        didSet {
            defaults.set(dictationModelRaw, for: .dictationModel)
            report(.dictationModel)
        }
    }
    var dictationIndicatorStyleRaw: String = SettingKey.dictationIndicatorStyleRaw.defaultString {
        didSet {
            defaults.set(dictationIndicatorStyleRaw, for: .dictationIndicatorStyleRaw)
            report(.dictationIndicatorStyleRaw)
        }
    }
    var dictationMode: DictationMode {
        DictationMode(rawValue: dictationModeRaw) ?? .pushToTalk
    }
    var dictationIndicatorStyle: DictationIndicatorStyle {
        DictationIndicatorStyle(rawValue: dictationIndicatorStyleRaw) ?? .nearField
    }
    var dictationCleanupPromptID: String = SettingKey.dictationCleanupPromptID.defaultString {
        didSet {
            defaults.set(dictationCleanupPromptID, for: .dictationCleanupPromptID)
        }
    }
    var dictationPerAppOverridesJSON: String = SettingKey.dictationPerAppOverridesJSON.defaultString {
        didSet {
            defaults.set(dictationPerAppOverridesJSON, for: .dictationPerAppOverridesJSON)
            report(.dictationPerAppOverridesJSON)
        }
    }

    // MARK: - Shortcuts

    var micHotkeyKeyCode: Int = SettingKey.micHotkeyKeyCode.defaultInt { didSet { defaults.set(micHotkeyKeyCode, for: .micHotkeyKeyCode) } } // kVK_ANSI_R
    var micHotkeyModifiers: Int = SettingKey.micHotkeyModifiers.defaultInt { didSet { defaults.set(micHotkeyModifiers, for: .micHotkeyModifiers) } } // ⌃⌥
    var micHotkeyEnabled: Bool = SettingKey.micHotkeyEnabled.defaultBool { didSet { defaults.set(micHotkeyEnabled, for: .micHotkeyEnabled) } }
    var captionsHotkeyKeyCode: Int = SettingKey.captionsHotkeyKeyCode.defaultInt { didSet { defaults.set(captionsHotkeyKeyCode, for: .captionsHotkeyKeyCode) } }
    var captionsHotkeyModifiers: Int = SettingKey.captionsHotkeyModifiers.defaultInt { didSet { defaults.set(captionsHotkeyModifiers, for: .captionsHotkeyModifiers) } }
    var captionsHotkeyEnabled: Bool = SettingKey.captionsHotkeyEnabled.defaultBool { didSet { defaults.set(captionsHotkeyEnabled, for: .captionsHotkeyEnabled) } }
    var scratchpadHotkeyKeyCode: Int = SettingKey.scratchpadHotkeyKeyCode.defaultInt { didSet { defaults.set(scratchpadHotkeyKeyCode, for: .scratchpadHotkeyKeyCode) } }
    var scratchpadHotkeyModifiers: Int = SettingKey.scratchpadHotkeyModifiers.defaultInt { didSet { defaults.set(scratchpadHotkeyModifiers, for: .scratchpadHotkeyModifiers) } }
    var scratchpadHotkeyEnabled: Bool = SettingKey.scratchpadHotkeyEnabled.defaultBool { didSet { defaults.set(scratchpadHotkeyEnabled, for: .scratchpadHotkeyEnabled) } }
    var pauseHotkeyKeyCode: Int = SettingKey.pauseHotkeyKeyCode.defaultInt { didSet { defaults.set(pauseHotkeyKeyCode, for: .pauseHotkeyKeyCode) } }
    var pauseHotkeyModifiers: Int = SettingKey.pauseHotkeyModifiers.defaultInt { didSet { defaults.set(pauseHotkeyModifiers, for: .pauseHotkeyModifiers) } }
    var pauseHotkeyEnabled: Bool = SettingKey.pauseHotkeyEnabled.defaultBool { didSet { defaults.set(pauseHotkeyEnabled, for: .pauseHotkeyEnabled) } }
    var markerHotkeyKeyCode: Int = SettingKey.markerHotkeyKeyCode.defaultInt { didSet { defaults.set(markerHotkeyKeyCode, for: .markerHotkeyKeyCode) } }
    var markerHotkeyModifiers: Int = SettingKey.markerHotkeyModifiers.defaultInt { didSet { defaults.set(markerHotkeyModifiers, for: .markerHotkeyModifiers) } }
    var markerHotkeyEnabled: Bool = SettingKey.markerHotkeyEnabled.defaultBool { didSet { defaults.set(markerHotkeyEnabled, for: .markerHotkeyEnabled) } }
    var muteHotkeyKeyCode: Int = SettingKey.muteHotkeyKeyCode.defaultInt { didSet { defaults.set(muteHotkeyKeyCode, for: .muteHotkeyKeyCode) } }
    var muteHotkeyModifiers: Int = SettingKey.muteHotkeyModifiers.defaultInt { didSet { defaults.set(muteHotkeyModifiers, for: .muteHotkeyModifiers) } }
    var muteHotkeyEnabled: Bool = SettingKey.muteHotkeyEnabled.defaultBool { didSet { defaults.set(muteHotkeyEnabled, for: .muteHotkeyEnabled) } }
    var dictationKeyCode: Int = SettingKey.dictationKeyCode.defaultInt {
        didSet {
            guard oldValue != dictationKeyCode else { return }
            defaults.set(dictationKeyCode, for: .dictationKeyCode)
            report(.dictationKeyCode)
        }
    }
    var dictationKeyModifiers: Int = SettingKey.dictationKeyModifiers.defaultInt {
        didSet {
            guard oldValue != dictationKeyModifiers else { return }
            defaults.set(dictationKeyModifiers, for: .dictationKeyModifiers)
            report(.dictationKeyModifiers)
        }
    }
    /// The other mouse button that also works as the dictation key, by `NSEvent.buttonNumber`; 0 when none is set.
    var dictationMouseButton: Int = SettingKey.dictationMouseButton.defaultInt {
        didSet {
            guard oldValue != dictationMouseButton else { return }
            defaults.set(dictationMouseButton, for: .dictationMouseButton)
            report(.dictationMouseButton)
        }
    }
    var dictationCancelKeyCode: Int = SettingKey.dictationCancelKeyCode.defaultInt {
        didSet {
            guard oldValue != dictationCancelKeyCode else { return }
            defaults.set(dictationCancelKeyCode, for: .dictationCancelKeyCode)
            report(.dictationCancelKeyCode)
        }
    }
    var dictationCancelKeyModifiers: Int = SettingKey.dictationCancelKeyModifiers.defaultInt {
        didSet {
            guard oldValue != dictationCancelKeyModifiers else { return }
            defaults.set(dictationCancelKeyModifiers, for: .dictationCancelKeyModifiers)
            report(.dictationCancelKeyModifiers)
        }
    }
    /// The Edit by Voice key, `DictationEditTrigger.noKey` until one is recorded.
    var dictationEditKeyCode: Int = SettingKey.dictationEditKeyCode.defaultInt {
        didSet {
            guard oldValue != dictationEditKeyCode else { return }
            defaults.set(dictationEditKeyCode, for: .dictationEditKeyCode)
            report(.dictationEditKeyCode)
        }
    }
    var dictationEditKeyModifiers: Int = SettingKey.dictationEditKeyModifiers.defaultInt {
        didSet {
            guard oldValue != dictationEditKeyModifiers else { return }
            defaults.set(dictationEditKeyModifiers, for: .dictationEditKeyModifiers)
            report(.dictationEditKeyModifiers)
        }
    }
    /// The Ask by Voice key, `DictationEditTrigger.noKey` until one is recorded.
    var dictationQuestionKeyCode: Int = SettingKey.dictationQuestionKeyCode.defaultInt {
        didSet {
            guard oldValue != dictationQuestionKeyCode else { return }
            defaults.set(dictationQuestionKeyCode, for: .dictationQuestionKeyCode)
            report(.dictationQuestionKeyCode)
        }
    }
    var dictationQuestionKeyModifiers: Int = SettingKey.dictationQuestionKeyModifiers.defaultInt {
        didSet {
            guard oldValue != dictationQuestionKeyModifiers else { return }
            defaults.set(dictationQuestionKeyModifiers, for: .dictationQuestionKeyModifiers)
            report(.dictationQuestionKeyModifiers)
        }
    }
    /// The Dictate and Translate key, `DictationEditTrigger.noKey` until one is recorded.
    var dictationTranslateKeyCode: Int = SettingKey.dictationTranslateKeyCode.defaultInt {
        didSet {
            guard oldValue != dictationTranslateKeyCode else { return }
            defaults.set(dictationTranslateKeyCode, for: .dictationTranslateKeyCode)
            report(.dictationTranslateKeyCode)
        }
    }
    var dictationTranslateKeyModifiers: Int = SettingKey.dictationTranslateKeyModifiers.defaultInt {
        didSet {
            guard oldValue != dictationTranslateKeyModifiers else { return }
            defaults.set(dictationTranslateKeyModifiers, for: .dictationTranslateKeyModifiers)
            report(.dictationTranslateKeyModifiers)
        }
    }
    /// The language Dictate and Translate puts the words into, as a code; read at each press.
    var dictationTranslateTarget: String = SettingKey.dictationTranslateTarget.defaultString {
        didSet { defaults.set(dictationTranslateTarget, for: .dictationTranslateTarget) }
    }
    var dictationEditModifierFlags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: UInt(dictationEditKeyModifiers)).intersection([.command, .option, .control, .shift])
    }
    var dictationQuestionModifierFlags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: UInt(dictationQuestionKeyModifiers)).intersection([.command, .option, .control, .shift])
    }
    var dictationTranslateModifierFlags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: UInt(dictationTranslateKeyModifiers)).intersection([.command, .option, .control, .shift])
    }
    var dictationCancelModifierFlags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: UInt(dictationCancelKeyModifiers)).intersection([.command, .option, .control, .shift])
    }
    var dictationModifierFlags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: UInt(dictationKeyModifiers))
            .intersection(.deviceIndependentFlagsMask)
    }

    // MARK: - Microphone

    var useStreaming: Bool = SettingKey.useStreaming.defaultBool {
        didSet {
            defaults.set(useStreaming, for: .useStreaming)
            report(.useStreaming)
        }
    }
    var recordingMaxMinutes: Int = SettingKey.recordingMaxMinutes.defaultInt { didSet { defaults.set(recordingMaxMinutes, for: .recordingMaxMinutes) } }
    var recordingCountInSeconds: Int = SettingKey.recordingCountInSeconds.defaultInt { didSet { defaults.set(recordingCountInSeconds, for: .recordingCountInSeconds) } }
    var recordingStopActionRaw: String = SettingKey.recordingStopAction.defaultString {
        didSet { defaults.set(recordingStopActionRaw, for: .recordingStopAction) }
    }
    var recordingStopAction: RecordingStopAction {
        get { RecordingStopAction(rawValue: recordingStopActionRaw) ?? .transcribe }
        set { recordingStopActionRaw = newValue.rawValue }
    }
    var autoMuteWhileRecording: Bool = SettingKey.autoMuteWhileRecording.defaultBool { didSet { defaults.set(autoMuteWhileRecording, for: .autoMuteWhileRecording) } }
    var autoPauseMediaWhileRecording: Bool = SettingKey.autoPauseMediaWhileRecording.defaultBool { didSet { defaults.set(autoPauseMediaWhileRecording, for: .autoPauseMediaWhileRecording) } }
    var showRecordingStatusItem: Bool = SettingKey.showRecordingStatusItem.defaultBool { didSet { defaults.set(showRecordingStatusItem, for: .showRecordingStatusItem) } }
    var showRecordingPill: Bool = SettingKey.showRecordingPill.defaultBool { didSet { defaults.set(showRecordingPill, for: .showRecordingPill) } }
    /// The names a marker can be given while a take records, as typed in Settings; an empty list leaves markers plain.
    var markerLabels: [String] = [] { didSet { defaults.writeJSON(markerLabels, for: .markerLabels) } }
    /// The microphones a take tries, first to last; empty means the system default.
    var inputDeviceOrder: [PreferredMicrophone] = [] {
        didSet {
            defaults.writeJSON(inputDeviceOrder, for: .inputDeviceOrder)
            defaults.set(inputDeviceOrder.first?.uid ?? "", for: .inputDeviceUID)
        }
    }

    // MARK: - Record Meetings

    var meetingAutoRecord: Bool = SettingKey.meetingAutoRecord.defaultBool { didSet { defaults.set(meetingAutoRecord, for: .meetingAutoRecord) } }
    /// A call that ends quietly finishes its take after a countdown, unless the take is kept.
    var meetingAutoStop: Bool = SettingKey.meetingAutoStop.defaultBool { didSet { defaults.set(meetingAutoStop, for: .meetingAutoStop) } }
    var meetingCaptureAppOnly: Bool = SettingKey.meetingCaptureAppOnly.defaultBool { didSet { defaults.set(meetingCaptureAppOnly, for: .meetingCaptureAppOnly) } }
    /// A meeting take records your microphone too, as a second track beside the Mac audio.
    var meetingRecordsMicrophone: Bool = SettingKey.meetingRecordsMicrophone.defaultBool { didSet { defaults.set(meetingRecordsMicrophone, for: .meetingRecordsMicrophone) } }
    /// A Mac take shows its transcript as it records and swaps in the full transcription when it stops.
    var meetingLiveTranscript: Bool = SettingKey.meetingLiveTranscript.defaultBool { didSet { defaults.set(meetingLiveTranscript, for: .meetingLiveTranscript) } }
    /// A meeting take is named after the calendar event under way when it starts.
    var meetingTitlesFromCalendar: Bool = SettingKey.meetingTitlesFromCalendar.defaultBool {
        didSet { defaults.set(meetingTitlesFromCalendar, for: .meetingTitlesFromCalendar) }
    }
    /// A meeting take keeps the guests of the calendar event under way as names to offer for its speakers.
    var meetingSpeakersFromCalendar: Bool = SettingKey.meetingSpeakersFromCalendar.defaultBool {
        didSet { defaults.set(meetingSpeakersFromCalendar, for: .meetingSpeakersFromCalendar) }
    }
    /// Home lists the calendar's next meetings, and Parola offers to record one as it starts.
    var upcomingMeetingsFromCalendar: Bool = SettingKey.upcomingMeetingsFromCalendar.defaultBool {
        didSet {
            defaults.set(upcomingMeetingsFromCalendar, for: .upcomingMeetingsFromCalendar)
            report(.upcomingMeetingsFromCalendar, differs: oldValue != upcomingMeetingsFromCalendar)
        }
    }

    // MARK: - Windows

    /// The user closed the panel before, so the pill shows instead until they open it again.
    var liveTranscriptPanelClosed: Bool = SettingKey.liveTranscriptPanelClosed.defaultBool {
        didSet { defaults.set(liveTranscriptPanelClosed, for: .liveTranscriptPanelClosed) }
    }
    var liveTranscriptKeepOnTop: Bool = SettingKey.liveTranscriptKeepOnTop.defaultBool {
        didSet { defaults.set(liveTranscriptKeepOnTop, for: .liveTranscriptKeepOnTop) }
    }
    var scratchpadKeepOnTop: Bool = SettingKey.scratchpadKeepOnTop.defaultBool {
        didSet {
            defaults.set(scratchpadKeepOnTop, for: .scratchpadKeepOnTop)
            report(.scratchpadKeepOnTop)
        }
    }
    var mainWindowAlwaysOnTop: Bool = SettingKey.mainWindowAlwaysOnTop.defaultBool { didSet { defaults.set(mainWindowAlwaysOnTop, for: .mainWindowAlwaysOnTop) } }

    // MARK: - Transcript Display

    var transcriptDisplayModeRaw: String = SettingKey.transcriptDisplayMode.defaultString {
        didSet {
            defaults.set(transcriptDisplayModeRaw, for: .transcriptDisplayMode)
            report(.transcriptDisplayModeChanged, differs: oldValue != transcriptDisplayModeRaw)
            report(.transcriptDisplayMode)
        }
    }

    var transcriptDisplayMode: TranscriptDisplayMode {
        get { TranscriptDisplayMode(rawValue: transcriptDisplayModeRaw) ?? .transcript }
        set { transcriptDisplayModeRaw = newValue.rawValue }
    }
    var transcriptTextSizeStep: Int = SettingKey.transcriptTextSizeStep.defaultInt { didSet { defaults.set(transcriptTextSizeStep, for: .transcriptTextSizeStep) } }

    // MARK: - Playback

    var hidesVideo: Bool = SettingKey.hidesVideo.defaultBool { didSet { defaults.set(hidesVideo, for: .hidesVideo) } }
    var skipSilences: Bool = SettingKey.skipSilences.defaultBool { didSet { defaults.set(skipSilences, for: .skipSilences) } }
    var playbackRate: Double = SettingKey.playbackRate.defaultDouble {
        didSet {
            guard playbackRate != oldValue else { return }
            defaults.set(playbackRate, for: .playbackRate)
            report(.playbackRate)
        }
    }

    // MARK: - Export

    var subtitleFPS: Double = SettingKey.subtitleFPS.defaultDouble { didSet { defaults.set(subtitleFPS, for: .subtitleFPS) } }
    var subtitleCaptionLengthRaw: String = SettingKey.subtitleCaptionLength.defaultString { didSet { defaults.set(subtitleCaptionLengthRaw, for: .subtitleCaptionLength) } }
    var subtitleCaptionLength: CaptionLength {
        CaptionLength(rawValue: subtitleCaptionLengthRaw) ?? .none
    }
    var showSubtitleQC: Bool = SettingKey.showSubtitleQC.defaultBool { didSet { defaults.set(showSubtitleQC, for: .showSubtitleQC) } }
    var markdownTimestamps: Bool = SettingKey.markdownTimestamps.defaultBool { didSet { defaults.set(markdownTimestamps, for: .markdownTimestamps) } }
    var txtExportTimestamps: Bool = SettingKey.txtExportTimestamps.defaultBool { didSet { defaults.set(txtExportTimestamps, for: .txtExportTimestamps) } }
    var burnFontSizeRaw: String = SettingKey.burnFontSize.defaultString { didSet { defaults.set(burnFontSizeRaw, for: .burnFontSize) } }
    var burnTextColorRaw: String = SettingKey.burnTextColor.defaultString { didSet { defaults.set(burnTextColorRaw, for: .burnTextColor) } }
    var burnFontSize: BurnFontSize { BurnFontSize(rawValue: burnFontSizeRaw) ?? .medium }
    var burnTextColor: BurnTextColor { BurnTextColor(rawValue: burnTextColorRaw) ?? .white }
    var burnOutline: Bool = SettingKey.burnOutline.defaultBool { didSet { defaults.set(burnOutline, for: .burnOutline) } }
    var htmlExportThemeRaw: String = SettingKey.htmlExportTheme.defaultString { didSet { defaults.set(htmlExportThemeRaw, for: .htmlExportTheme) } }
    var autoExportFolder: AutoExportFolder? {
        didSet {
            if let autoExportFolder { defaults.writeJSON(autoExportFolder, for: .autoExportFolder) } else {
                defaults.removeObject(for: .autoExportFolder)
            }
        }
    }
    var autoExportRecording: Bool = SettingKey.autoExportRecording.defaultBool { didSet { defaults.set(autoExportRecording, for: .autoExportRecording) } }
    var autoExportSummary: Bool = SettingKey.autoExportSummary.defaultBool { didSet { defaults.set(autoExportSummary, for: .autoExportSummary) } }
    var autoExportDocument: Bool = SettingKey.autoExportDocument.defaultBool { didSet { defaults.set(autoExportDocument, for: .autoExportDocument) } }

    // MARK: - Library

    var librarySortOrder: LibrarySortOrder = .newest {
        didSet {
            defaults.set(librarySortOrder.rawValue, for: .librarySortOrder)
            report(.librarySortOrder)
        }
    }
    var libraryGroupsByDate: Bool = SettingKey.libraryGroupsByDate.defaultBool { didSet { defaults.set(libraryGroupsByDate, for: .libraryGroupsByDate) } }
    var libraryLayout: LibraryLayout = .list { didSet { defaults.set(libraryLayout.rawValue, for: .libraryLayout) } }
    /// The empty library's Microphone | System Audio choice.
    var lastRecordSource: AppModel.RecordSource = .microphone { didSet { defaults.set(lastRecordSource.rawValue, for: .lastRecordSource) } }
    var queueSaveToFolder: UUID? { didSet { defaults.set(queueSaveToFolder?.uuidString ?? "", for: .queueSaveToFolder) } }
    var lastFindQuery: String = SettingKey.lastFindQuery.defaultString { didSet { defaults.set(lastFindQuery, for: .lastFindQuery) } }
    var recentFilesRaw: String = SettingKey.recentFiles.defaultString { didSet { defaults.set(recentFilesRaw, for: .recentFiles); cachedRecentFiles = nil } }
    @ObservationIgnored private var cachedRecentFiles: [URL]?
    var recentFiles: [URL] {
        get {
            // The raw read comes first so the Open Recent menu still tracks it on a cache hit.
            let raw = recentFilesRaw
            if let cachedRecentFiles { return cachedRecentFiles }
            var list = RecentFilesList(capacity: 10)
            list.decode(raw)
            cachedRecentFiles = list.urls
            return list.urls
        }
        set {
            var list = RecentFilesList(capacity: 10)
            for url in newValue.reversed() { list.note(url) }
            recentFilesRaw = list.encoded
        }
    }

    // MARK: - Models

    /// A deleted model leaves the choices that named it, so dictation and live text follow the default again instead of fetching it back.
    func forgetPicks(of model: String) {
        if dictationModelRaw == model { dictationModelRaw = "" }
        if liveTextModelRaw == model { liveTextModelRaw = "" }
        if pinnedModel == model { pinnedModel = "" }
    }

    var pinnedModel: String = SettingKey.pinnedModel.defaultString { didSet { defaults.set(pinnedModel, for: .pinnedModel) } }
    var modelKeepLoadedRaw: String = SettingKey.modelKeepLoaded.defaultString {
        didSet {
            defaults.set(modelKeepLoadedRaw, for: .modelKeepLoaded)
            report(.modelKeepLoaded, differs: modelKeepLoadedRaw != oldValue)
        }
    }
    var modelKeepLoaded: ModelKeepLoaded {
        get { ModelKeepLoaded(rawValue: modelKeepLoadedRaw) ?? .tenMinutes }
        set { modelKeepLoadedRaw = newValue.rawValue }
    }
    var liveComputeUnitsRaw: String = SettingKey.liveComputeUnits.defaultString {
        didSet {
            defaults.set(liveComputeUnitsRaw, for: .liveComputeUnits)
            report(.liveComputeUnits, differs: liveComputeUnitsRaw != oldValue)
        }
    }
    var liveComputeUnits: LiveComputeUnits {
        get { LiveComputeUnits(rawValue: liveComputeUnitsRaw) ?? .neuralEngine }
        set { liveComputeUnitsRaw = newValue.rawValue }
    }

    // MARK: - Summary

    var summaryOptions: SummaryOptions = .default {
        didSet { defaults.writeJSON(summaryOptions, for: .summaryOptions) }
    }
    var autostartSummary: Bool = SettingKey.autostartSummary.defaultBool {
        didSet { defaults.set(autostartSummary, for: .autostartSummary) }
    }
}
