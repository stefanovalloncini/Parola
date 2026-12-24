import Foundation
import ParolaCore
import ParolaDictation

/// Every persisted setting, in the order its pane lists it. The raw value is the defaults key.
enum SettingKey: String, CaseIterable, Sendable {
    // MARK: - General
    case useStreaming
    case karaokeHighlight
    case seekOnDoubleClick
    case generateCardMetadata
    case showAITitles
    case showAISummaries
    case customTitlePrompt
    case customSummaryPrompt
    case openEntriesInNewWindow
    case playSoundWhenFinished
    case notifyWhenFinished
    case notifyWhenFinishedMinutes
    case appVisibilityMode
    case duplicateImportPolicy
    case severalFilesPolicy
    case showTips
    case removesTranscribedAudio
    case audioRetentionDays
    case showTitlesInWidgets

    // MARK: - Customization
    case appTheme
    case monospacedTimestamps
    case serifTranscript
    case showTranscriptTimestamps
    case showTimestampMilliseconds
    case videoCaptionSize
    case videoCaptionSpeakerNames
    case appAccentColor
    case themeIsCustom
    case themeCustomPaletteJSON

    // MARK: - Watched Folders
    case watchedFolders

    // MARK: - Record Meetings
    case meetingDetectorEnabled
    case meetingAutoRecord
    case meetingAutoStop
    case meetingCaptureAppOnly
    case meetingRecordsMicrophone
    case meetingLiveTranscript
    case meetingTitlesFromCalendar
    case meetingSpeakersFromCalendar
    case upcomingMeetingsFromCalendar

    // MARK: - Shortcuts and Dictation
    case micHotkeyEnabled
    case micHotkeyKeyCode
    case micHotkeyModifiers
    case captionsHotkeyEnabled
    case captionsHotkeyKeyCode
    case captionsHotkeyModifiers
    case scratchpadHotkeyEnabled
    case scratchpadHotkeyKeyCode
    case scratchpadHotkeyModifiers
    case pauseHotkeyEnabled
    case pauseHotkeyKeyCode
    case pauseHotkeyModifiers
    case markerHotkeyEnabled
    case markerHotkeyKeyCode
    case markerHotkeyModifiers
    case muteHotkeyEnabled
    case muteHotkeyKeyCode
    case muteHotkeyModifiers
    case dictationEnabled
    case dictationModeRaw
    case dictationModel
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
    case dictationTranslateTarget
    case dictationIndicatorStyleRaw
    case dictationCleanupPromptID
    case dictationPerAppOverridesJSON
    case dictationHudOpacity
    case dictationStripSelfCorrections
    case dictationSpokenPunctuation
    case dictationPasteDelayMs
    case dictationMatchesKeyboardLanguage
    case dictationSounds
    case dictationPressesReturn
    case dictationEndWordSends
    case dictationContextSelection
    case dictationContextClipboard
    case dictationContextScreen
    case dictationContextField
    case dictationContextFieldOnline
    case dictationHistoryEnabled
    case dictationHistoryRetentionRaw
    case dictationHistoryKeepsAudio
    case libraryShortcuts
    case shortcutsInSidebar
    case shortcutsOnLibraryPage
    case hiddenRecordApps

    // MARK: - Microphone
    case inputDeviceUID
    case inputDeviceOrder
    case recordingMaxMinutes
    case recordingCountInSeconds
    case recordingStopAction
    case autoMuteWhileRecording
    case autoPauseMediaWhileRecording
    case showRecordingStatusItem
    case showRecordingPill
    case markerLabels

    // MARK: - Live Captions
    case liveCaptionsTranslateTarget
    case liveCaptionsSource
    case liveTextModel

    // MARK: - Snippets, Words, Translation
    case snippets
    case dictationCorrectionsEnabled
    case learnsFromFixes
    case wordRules
    case correctionRules
    case learnedWordsRejected
    case translate
    case translationSideBySide
    case autoTranslate
    case autoTranslateTarget
    case autoTranslateTakes
    case autoTranslateEngine
    case autoTranslateRules

    // MARK: - Read Aloud and People
    case readAloudVoices
    case readAloudRate
    case showMostUsedPeople
    case voiceRecognitionEnabled
    case suggestSpeakerNames

    // MARK: - Transcription Defaults
    case selectedModel
    case selectedLanguageRaw
    case expectedSpeakersRaw
    case pausePlayerOnAppHidden
    case initialPrompt
    case wordTimestamps
    case removeHesitations
    case joinSentences
    case removeRepeatedLines
    case removeLeadingDashes
    case maximumSegmentLength
    case diarize
    case diarizeFiles
    case diarizeMicrophone
    case diarizeSystemAudio
    case whisperChunksAtPauses
    case whisperTemperature
    case whisperSamplingCandidates
    case cloudTranscriptionService

    // MARK: - Ignored Segments
    case ignoredSegmentRules
    case findReplaceRules

    // MARK: - Export Presets
    case exportPresets
    case subtitleCaptionLength
    case markdownTimestamps
    case txtExportTimestamps
    case htmlExportTheme
    case hidesPersonalData
    case personalDataLeftKinds
    case personalDataWords

    // MARK: - Batch Export
    case batchExportPresets
    case batchExportFormats
    case batchExportToSourceFolder
    case batchExportIncludeTimestamps
    case batchExportFormatOptions

    // MARK: - Auto-Export and Send To
    case autoExportRules
    case autoExportFolder
    case autoExportRecording
    case autoExportSummary
    case autoExportDocument
    case destinations

    // MARK: - AI Services
    case aiServices
    case languageModelSelection
    case remoteAIAcknowledged
    case userPrivacyMode = "parola.userPrivacyMode"
    case hidesPersonalDataOnline

    // MARK: - Automation and Updates
    case automationBridgeEnabled
    /// Read by the command line tool and the MCP server as well, under `ToolTranscripts.keptInLibraryKey`.
    case keepsToolTranscripts
    case sparkleAutomatic
    /// Sparkle's own key, which it follows as it changes, so nothing has to hand it the value.
    case sparkleInstallsUpdates = "SUAutomaticallyUpdate"

    // MARK: - No pane
    case burnFontSize
    case burnTextColor
    case burnOutline
    case subtitleFPS
    case skipSilences
    case playbackRate
    case showSubtitleQC
    case hidesVideo
    case transcriptTextSizeStep
    case transcriptDisplayMode
    case mainWindowAlwaysOnTop
    case pinnedModel
    case modelKeepLoaded
    case liveComputeUnits
    case liveCaptionsFontSize = "liveCaptions.fontSize"
    case liveCaptionsOpacity = "liveCaptions.opacity"
    case presenterFontSize = "presenter.fontSize"
    case introductionComplete
    case modelOfferDeclined
    case summaryOptions
    case autostartSummary
    case libraryGroupsByDate
    case librarySortOrder
    case libraryLayout
    case lastRecordSource
    case queueSaveToFolder
    case shortcutsSidebarCollapsed

    // MARK: - Drag spots
    case recordingPillOrigin
    case dictationHUDSpots

    // MARK: - Not backed up
    case inspectorDetailsExpanded
    case inspectorInsightsExpanded
    case settingsParts
    case lastFindQuery
    case recentFiles
    case liveTranscriptPanelClosed
    case liveTranscriptKeepOnTop
    case scratchpadKeepOnTop
}

struct SettingDescriptor: Sendable {
    typealias BridgeWrite = @MainActor @Sendable (AppModel, AutomationValue) throws -> Void

    enum Kind: Sendable {
        case bool(Bool)
        case int(Int)
        case double(Double)
        case string(String)
        case ownerDecoded
    }

    enum Home: Sendable {
        case pane(SettingsPaneScope, also: SettingsPaneScope? = nil)
        case noPane
        case dragSpot(resetBy: SettingsPaneScope?)
        case notBackedUp
    }

    let kind: Kind
    let home: Home
    let survivesPaneReset: Bool
    let bridge: BridgeWrite?

    static func bool(_ fallback: Bool, _ home: Home, bridge: BridgeWrite? = nil) -> SettingDescriptor {
        SettingDescriptor(kind: .bool(fallback), home: home, survivesPaneReset: false, bridge: bridge)
    }

    static func int(_ fallback: Int, _ home: Home, bridge: BridgeWrite? = nil) -> SettingDescriptor {
        SettingDescriptor(kind: .int(fallback), home: home, survivesPaneReset: false, bridge: bridge)
    }

    static func double(_ fallback: Double, _ home: Home, bridge: BridgeWrite? = nil) -> SettingDescriptor {
        SettingDescriptor(kind: .double(fallback), home: home, survivesPaneReset: false, bridge: bridge)
    }

    static func string(_ fallback: String, _ home: Home, survives: Bool = false, bridge: BridgeWrite? = nil) -> SettingDescriptor {
        SettingDescriptor(kind: .string(fallback), home: home, survivesPaneReset: survives, bridge: bridge)
    }

    static func owner(_ home: Home, survives: Bool = false, bridge: BridgeWrite? = nil) -> SettingDescriptor {
        SettingDescriptor(kind: .ownerDecoded, home: home, survivesPaneReset: survives, bridge: bridge)
    }
}

extension SettingKey {
    var descriptor: SettingDescriptor {
        switch self {
        case .useStreaming: .bool(true, .pane(.general)) { $0.settings.useStreaming = try $1.settingBool() }
        case .seekOnDoubleClick: .bool(false, .pane(.general)) { $0.settings.seeksOnDoubleClick = try $1.settingBool() }
        case .karaokeHighlight: .bool(true, .pane(.general)) { $0.settings.karaokeHighlight = try $1.settingBool() }
        case .generateCardMetadata: .bool(true, .pane(.general)) { $0.settings.generatesCardMetadata = try $1.settingBool() }
        case .showAITitles: .bool(true, .pane(.general)) { $0.settings.showAITitles = try $1.settingBool() ? .always : .never }
        case .showAISummaries: .bool(true, .pane(.general)) { $0.settings.showAISummaries = try $1.settingBool() }
        case .customTitlePrompt: .string("", .pane(.general)) { $0.settings.customTitlePrompt = try $1.settingString() }
        case .customSummaryPrompt: .string("", .pane(.general)) { $0.settings.customSummaryPrompt = try $1.settingString() }
        case .openEntriesInNewWindow: .bool(false, .pane(.general)) { $0.settings.openEntriesInNewWindow = try $1.settingBool() }
        case .playSoundWhenFinished: .bool(false, .pane(.general)) { $0.settings.playSoundWhenFinished = try $1.settingBool() }
        case .notifyWhenFinished: .bool(true, .pane(.general)) { $0.settings.notifyWhenFinished = try $1.settingBool() }
        case .notifyWhenFinishedMinutes:
            .int(5, .pane(.general)) { $0.settings.notifyWhenFinishedMinutes = try $1.settingInt(oneOf: UserSettings.notifyMinuteChoices) }
        case .appVisibilityMode:
            .string(AppVisibilityMode.dockAndMenuBar.rawValue, .pane(.general)) { $0.settings.appVisibilityMode = try $1.settingChoice(AppVisibilityMode.self) }
        case .duplicateImportPolicy:
            .string(DuplicateImportPolicy.alwaysAsk.rawValue, .pane(.general)) { $0.settings.duplicateImportPolicy = try $1.settingChoice(DuplicateImportPolicy.self) }
        case .severalFilesPolicy:
            .string(SeveralFilesPolicy.addToQueue.rawValue, .pane(.general)) { $0.settings.severalFilesPolicy = try $1.settingChoice(SeveralFilesPolicy.self) }
        case .showTips: .bool(true, .pane(.general))
        case .removesTranscribedAudio: .bool(false, .pane(.general))
        case .audioRetentionDays: .int(0, .pane(.general))
        case .showTitlesInWidgets: .bool(true, .pane(.general))

        case .appTheme: .string("system", .pane(.customization)) { $0.settings.appTheme = try $1.settingString(oneOf: ["system", "light", "dark"]) }
        case .monospacedTimestamps: .bool(true, .pane(.customization)) { $0.settings.monospacedTimestamps = try $1.settingBool() }
        case .serifTranscript: .bool(false, .pane(.customization)) { $0.settings.serifTranscript = try $1.settingBool() }
        case .showTranscriptTimestamps: .bool(true, .pane(.customization)) { $0.settings.showTranscriptTimestamps = try $1.settingBool() }
        case .showTimestampMilliseconds: .bool(false, .pane(.customization)) { $0.settings.showTimestampMilliseconds = try $1.settingBool() }
        case .videoCaptionSize: .string(VideoCaptionSize.medium.rawValue, .pane(.customization)) {
            $0.defaults.set(try $1.settingChoice(VideoCaptionSize.self).rawValue, for: .videoCaptionSize)
        }
        case .videoCaptionSpeakerNames: .bool(false, .pane(.customization)) { $0.defaults.set(try $1.settingBool(), for: .videoCaptionSpeakerNames) }
        case .appAccentColor: .string(ThemePreset.defaultPreset.rawValue, .pane(.customization)) { model, value in
            let preset = try value.settingChoice(ThemePreset.self)
            model.repaintThemeIfPaletteMoved { model.settings.appAccentRaw = preset.rawValue }
        }
        case .themeIsCustom: .bool(false, .pane(.customization))
        case .themeCustomPaletteJSON: .string("", .pane(.customization))

        case .watchedFolders: .owner(.pane(.watchedFolders), survives: true)

        case .meetingDetectorEnabled: .bool(AppVariant.current == .standard, .pane(.recordMeetings)) { model, value in
            model.defaults.set(try value.settingBool(), for: .meetingDetectorEnabled)
            if model.activeSideEffects.contains(.meetingDetector) { model.meetingDetector.reloadFromDefaults() }
        }
        case .meetingAutoRecord: .bool(false, .pane(.recordMeetings)) { $0.settings.meetingAutoRecord = try $1.settingBool() }
        case .meetingAutoStop: .bool(false, .pane(.recordMeetings)) { $0.settings.meetingAutoStop = try $1.settingBool() }
        case .meetingCaptureAppOnly: .bool(false, .pane(.recordMeetings))
        case .meetingRecordsMicrophone: .bool(true, .pane(.recordMeetings)) { $0.settings.meetingRecordsMicrophone = try $1.settingBool() }
        case .meetingLiveTranscript: .bool(true, .pane(.recordMeetings)) { $0.settings.meetingLiveTranscript = try $1.settingBool() }
        case .meetingTitlesFromCalendar: .bool(false, .pane(.recordMeetings))
        case .meetingSpeakersFromCalendar: .bool(false, .pane(.recordMeetings))
        case .upcomingMeetingsFromCalendar: .bool(false, .pane(.recordMeetings))

        case .micHotkeyEnabled: .bool(false, .pane(.shortcuts))
        case .micHotkeyKeyCode: .int(15, .pane(.shortcuts))
        case .micHotkeyModifiers: .int(786721, .pane(.shortcuts))
        case .captionsHotkeyEnabled: .bool(false, .pane(.shortcuts))
        case .captionsHotkeyKeyCode: .int(37, .pane(.shortcuts))
        case .captionsHotkeyModifiers: .int(786432, .pane(.shortcuts))
        case .scratchpadHotkeyEnabled: .bool(false, .pane(.shortcuts))
        case .scratchpadHotkeyKeyCode: .int(1, .pane(.shortcuts))
        case .scratchpadHotkeyModifiers: .int(786432, .pane(.shortcuts))
        case .pauseHotkeyEnabled, .markerHotkeyEnabled, .muteHotkeyEnabled: .bool(false, .pane(.shortcuts))
        case .pauseHotkeyKeyCode, .markerHotkeyKeyCode, .muteHotkeyKeyCode: .int(SystemShortcut.noKey, .pane(.shortcuts))
        case .pauseHotkeyModifiers, .markerHotkeyModifiers, .muteHotkeyModifiers: .int(0, .pane(.shortcuts))
        case .dictationEnabled: .bool(false, .pane(.dictation)) { $0.settings.dictationEnabled = try $1.settingBool() }
        case .dictationModeRaw: .string(DictationMode.pushToTalk.rawValue, .pane(.dictation)) { $0.settings.dictationModeRaw = try $1.settingChoice(DictationMode.self).rawValue }
        case .dictationModel: .string("", .pane(.dictation)) { $0.settings.dictationModelRaw = try $1.settingString() }
        case .dictationKeyCode: .int(54, .pane(.dictation, also: .shortcuts)) { model, value in
            let code = try value.settingInt()
            guard (0...Int(UInt16.max)).contains(code) else {
                throw AutomationError.invalidArgs(field: "value", reason: "must be a key code from 0 to \(UInt16.max)")
            }
            model.defaults.set(code, for: .dictationKeyCode)
            model.settings.dictationKeyCode = code
        }
        case .dictationKeyModifiers: .int(0, .pane(.dictation, also: .shortcuts))
        case .dictationMouseButton: .int(0, .pane(.shortcuts))
        case .dictationCancelKeyCode: .int(53, .pane(.shortcuts))
        case .dictationCancelKeyModifiers: .int(0, .pane(.shortcuts))
        case .dictationEditKeyCode: .int(DictationEditTrigger.noKey, .pane(.shortcuts))
        case .dictationEditKeyModifiers: .int(0, .pane(.shortcuts))
        case .dictationQuestionKeyCode: .int(DictationEditTrigger.noKey, .pane(.shortcuts))
        case .dictationQuestionKeyModifiers: .int(0, .pane(.shortcuts))
        case .dictationTranslateKeyCode: .int(DictationEditTrigger.noKey, .pane(.shortcuts))
        case .dictationTranslateKeyModifiers: .int(0, .pane(.shortcuts))
        case .dictationTranslateTarget: .string("en", .pane(.shortcuts)) { $0.settings.dictationTranslateTarget = try $1.settingString() }
        case .dictationIndicatorStyleRaw:
            .string(DictationIndicatorStyle.nearField.rawValue, .pane(.dictation)) { $0.settings.dictationIndicatorStyleRaw = try $1.settingChoice(DictationIndicatorStyle.self).rawValue }
        case .dictationCleanupPromptID: .string("", .pane(.dictation)) { $0.settings.dictationCleanupPromptID = try $1.settingString() }
        case .dictationPerAppOverridesJSON:
            .string("{}", .pane(.dictation), survives: true) { $0.settings.dictationPerAppOverridesJSON = try $1.settingString() }
        case .dictationHudOpacity: .double(1, .pane(.dictation))
        case .dictationStripSelfCorrections: .bool(false, .pane(.dictation))
        case .dictationSpokenPunctuation:
            .string("", .pane(.dictation)) { $0.settings.dictationSpokenPunctuationRaw = try $1.settingString(oneOf: ["", "on", "off"]) }
        case .dictationPasteDelayMs: .int(0, .pane(.dictation))
        case .dictationMatchesKeyboardLanguage:
            .bool(false, .pane(.dictation)) { $0.settings.dictationMatchesKeyboardLanguage = try $1.settingBool() }
        case .dictationSounds: .bool(false, .pane(.dictation)) { $0.settings.dictationSounds = try $1.settingBool() }
        case .dictationPressesReturn: .bool(false, .pane(.dictation))
        case .dictationEndWordSends: .bool(false, .pane(.dictation))
        case .dictationContextSelection: .bool(false, .pane(.dictation))
        case .dictationContextClipboard: .bool(false, .pane(.dictation))
        case .dictationContextScreen: .bool(false, .pane(.dictation))
        case .dictationContextField: .bool(true, .pane(.dictation))
        case .dictationContextFieldOnline: .bool(false, .pane(.dictation))
        case .dictationHistoryEnabled: .bool(true, .pane(.dictation)) { $0.settings.dictationHistoryEnabled = try $1.settingBool() }
        case .dictationHistoryRetentionRaw:
            .string(DictationHistoryRetention.thirtyDays.rawValue, .pane(.dictation)) {
                $0.settings.dictationHistoryRetentionRaw = try $1.settingChoice(DictationHistoryRetention.self).rawValue
            }
        case .dictationHistoryKeepsAudio: .bool(true, .pane(.dictation)) { $0.settings.dictationHistoryKeepsAudio = try $1.settingBool() }
        case .libraryShortcuts: .owner(.pane(.shortcuts))
        case .shortcutsInSidebar: .bool(true, .pane(.shortcuts))
        case .shortcutsOnLibraryPage: .string(LibraryPageShortcuts.whenSidebarHidden.rawValue, .pane(.shortcuts))
        case .hiddenRecordApps: .string("", .pane(.shortcuts))

        case .inputDeviceUID: .string("", .pane(.microphone))
        case .inputDeviceOrder: .owner(.pane(.microphone))
        case .recordingMaxMinutes: .int(0, .pane(.microphone))
        case .recordingCountInSeconds: .int(0, .pane(.microphone))
        case .recordingStopAction:
            .string(RecordingStopAction.transcribe.rawValue, .pane(.microphone)) { $0.settings.recordingStopAction = try $1.settingChoice(RecordingStopAction.self) }
        case .autoMuteWhileRecording: .bool(false, .pane(.microphone))
        case .autoPauseMediaWhileRecording: .bool(false, .pane(.microphone))
        case .showRecordingStatusItem: .bool(true, .pane(.microphone)) { $0.settings.showRecordingStatusItem = try $1.settingBool() }
        case .showRecordingPill: .bool(true, .pane(.microphone)) { $0.settings.showRecordingPill = try $1.settingBool() }
        case .markerLabels: .owner(.pane(.microphone), survives: true)

        case .liveCaptionsTranslateTarget: .string("", .pane(.liveCaptions)) { $0.settings.liveCaptionsTranslateTarget = try $1.settingString() }
        case .liveCaptionsSource: .string("microphone", .pane(.liveCaptions))
        case .liveTextModel: .string("", .pane(.liveCaptions, also: .recordMeetings)) { $0.settings.liveTextModelRaw = try $1.settingString() }

        case .snippets: .owner(.pane(.snippets), survives: true)
        case .dictationCorrectionsEnabled: .bool(true, .pane(.words)) { $0.settings.dictationCorrectionsEnabled = try $1.settingBool() }
        case .learnsFromFixes: .bool(true, .pane(.words)) { $0.settings.learnsFromFixes = try $1.settingBool() }
        case .wordRules: .owner(.pane(.words), survives: true)
        case .correctionRules: .owner(.pane(.words), survives: true)
        case .learnedWordsRejected: .owner(.pane(.words), survives: true)
        case .translate: .bool(false, .pane(.translation)) { $0.settings.translate = try $1.settingBool() }
        case .translationSideBySide: .bool(true, .pane(.translation)) { $0.settings.translationSideBySide = try $1.settingBool() }
        case .autoTranslate: .bool(false, .pane(.translation)) { $0.settings.autoTranslate = try $1.settingBool() }
        case .autoTranslateTarget: .string("en", .pane(.translation)) { $0.settings.autoTranslateTarget = try $1.settingString() }
        case .autoTranslateTakes: .string(AutoTranslateTake.raw(AutoTranslateTake.all), .pane(.translation)) {
            $0.settings.autoTranslateTakesRaw = try $1.settingString()
        }
        case .autoTranslateEngine: .string(AutoTranslateEngine.apple.rawValue, .pane(.translation)) {
            $0.settings.autoTranslateEngineRaw = try $1.settingChoice(AutoTranslateEngine.self).rawValue
        }
        case .autoTranslateRules:
            .string("{}", .pane(.translation), survives: true) { $0.settings.autoTranslateRulesJSON = try $1.settingString() }

        case .readAloudVoices: .owner(.pane(.readAloud)) { model, value in
            let saved = try value.settingString()
            model.defaults.set(saved, for: .readAloudVoices)
            model.settings.readAloudVoices = ReadAloudVoices.decodeSaved(saved)
        }
        case .readAloudRate: .double(1, .pane(.readAloud)) { model, value in
            let rate = try value.settingDouble()
            guard ReadAloudController.speeds.contains(rate) else {
                let speeds = ReadAloudController.speeds.map { String(format: "%g", $0) }.joined(separator: ", ")
                throw AutomationError.invalidArgs(field: "value", reason: "must be one of: \(speeds)")
            }
            model.settings.readAloudRate = rate
        }
        case .showMostUsedPeople: .bool(true, .pane(.people)) { $0.settings.showMostUsedPeople = try $1.settingBool() }
        case .voiceRecognitionEnabled: .bool(false, .pane(.people)) { $0.settings.voiceRecognitionEnabled = try $1.settingBool() }
        case .suggestSpeakerNames: .bool(true, .pane(.people)) { $0.settings.suggestsSpeakerNames = try $1.settingBool() }

        case .selectedModel: .owner(.pane(.transcriptionDefaults)) { model, value in
            model.settings.selectedModel = try value.settingString()
            model.refreshModelList()
        }
        case .selectedLanguageRaw: .string("", .pane(.transcriptionDefaults)) { model, value in
            let language = try value.settingString()
            model.settings.selectedLanguage = language.isEmpty ? nil : language
        }
        case .expectedSpeakersRaw: .int(0, .pane(.transcriptionDefaults))
        case .pausePlayerOnAppHidden: .bool(false, .pane(.transcriptionDefaults))
        case .initialPrompt: .string("", .pane(.transcriptionDefaults)) { $0.settings.initialPrompt = try $1.settingString() }
        case .wordTimestamps: .bool(false, .pane(.transcriptionDefaults)) { $0.settings.wordTimestamps = try $1.settingBool() }
        case .removeHesitations: .bool(false, .pane(.transcriptionDefaults)) { $0.settings.removeHesitations = try $1.settingBool() }
        case .joinSentences: .bool(true, .pane(.transcriptionDefaults)) { $0.settings.joinsSentences = try $1.settingBool() }
        case .removeRepeatedLines: .bool(true, .pane(.transcriptionDefaults)) { $0.settings.removesRepeatedLines = try $1.settingBool() }
        case .removeLeadingDashes: .bool(false, .pane(.transcriptionDefaults)) { $0.settings.removesLeadingDashes = try $1.settingBool() }
        case .maximumSegmentLength: .int(0, .pane(.transcriptionDefaults)) {
            $0.settings.maximumSegmentLength = try $1.settingInt(oneOf: UserSettings.segmentLengthChoices)
        }
        case .diarize: .bool(false, .pane(.transcriptionDefaults)) { $0.settings.diarize = try $1.settingBool() }
        case .diarizeFiles:
            .string("", .pane(.transcriptionDefaults)) { $0.settings.diarizeFilesRaw = try $1.settingString(oneOf: ["", "on", "off"]) }
        case .diarizeMicrophone:
            .string("", .pane(.transcriptionDefaults)) { $0.settings.diarizeMicrophoneRaw = try $1.settingString(oneOf: ["", "on", "off"]) }
        case .diarizeSystemAudio:
            .string("", .pane(.transcriptionDefaults)) { $0.settings.diarizeSystemAudioRaw = try $1.settingString(oneOf: ["", "on", "off"]) }
        case .whisperChunksAtPauses: .bool(true, .pane(.transcriptionDefaults))
        case .whisperTemperature: .double(0, .pane(.transcriptionDefaults))
        case .whisperSamplingCandidates: .int(5, .pane(.transcriptionDefaults))
        case .cloudTranscriptionService: .string("", .pane(.transcriptionDefaults))

        case .ignoredSegmentRules: .owner(.pane(.ignoredSegments))
        case .findReplaceRules: .owner(.pane(.words), survives: true)

        case .exportPresets: .owner(.pane(.exportFormats), survives: true)
        case .subtitleCaptionLength: .string(CaptionLength.none.rawValue, .pane(.exportFormats))
        case .markdownTimestamps: .bool(false, .pane(.exportFormats))
        case .txtExportTimestamps: .bool(false, .pane(.exportFormats))
        case .htmlExportTheme: .string(HtmlExportTheme.light.rawValue, .pane(.exportFormats))
        // No bridge write: a program that reads transcripts must not be the one that stops hiding what is in them.
        case .hidesPersonalData: .bool(false, .pane(.exportFormats))
        case .personalDataLeftKinds: .string("", .pane(.exportFormats))
        case .personalDataWords: .string("", .pane(.exportFormats), survives: true)

        case .batchExportPresets: .owner(.pane(.batchExport))
        case .batchExportFormats: .string("txt,srt", .pane(.batchExport))
        case .batchExportToSourceFolder: .bool(true, .pane(.batchExport))
        case .batchExportIncludeTimestamps: .bool(false, .pane(.batchExport))
        case .batchExportFormatOptions: .string("{}", .pane(.batchExport))

        case .autoExportRules: .owner(.pane(.autoExport), survives: true)
        case .autoExportFolder: .owner(.pane(.autoExport), survives: true)
        case .autoExportRecording: .bool(false, .pane(.autoExport)) { $0.settings.autoExportRecording = try $1.settingBool() }
        case .autoExportSummary: .bool(false, .pane(.autoExport)) { $0.settings.autoExportSummary = try $1.settingBool() }
        case .autoExportDocument: .bool(false, .pane(.autoExport)) { $0.settings.autoExportDocument = try $1.settingBool() }
        case .destinations: .owner(.pane(.sendTo), survives: true)

        case .aiServices: .owner(.pane(.aiServices), survives: true)
        case .languageModelSelection: .owner(.pane(.aiServices))
        case .remoteAIAcknowledged: .bool(false, .pane(.aiServices)) { model, value in
            guard model.mode == .test else {
                throw AutomationError.precondition("remoteAIAcknowledged is only writable in --test-mode")
            }
            let acknowledged = try value.settingBool()
            model.defaults.set(acknowledged, for: .remoteAIAcknowledged)
            model.remoteAIAcknowledged = acknowledged
        }
        case .userPrivacyMode: .bool(false, .pane(.aiServices))
        case .hidesPersonalDataOnline: .bool(false, .pane(.aiServices))

        case .automationBridgeEnabled: .bool(Self.bridgeEnabledByDefault, .pane(.automation))
        case .keepsToolTranscripts: .bool(false, .pane(.automation))
        case .sparkleAutomatic: .bool(true, .pane(.updates))
        case .sparkleInstallsUpdates: .bool(false, .pane(.updates))

        case .burnFontSize: .string(BurnFontSize.medium.rawValue, .noPane)
        case .burnTextColor: .string(BurnTextColor.white.rawValue, .noPane)
        case .burnOutline: .bool(true, .noPane)
        case .subtitleFPS: .double(30, .noPane)
        case .skipSilences: .bool(false, .noPane)
        case .playbackRate: .double(1, .noPane)
        case .showSubtitleQC: .bool(false, .noPane)
        case .hidesVideo: .bool(false, .noPane)
        case .transcriptTextSizeStep:
            .int(0, .noPane) { $0.settings.transcriptTextSizeStep = try $1.settingInt(oneOf: Array(TranscriptTextStep.range)) }
        case .transcriptDisplayMode:
            .string(TranscriptDisplayMode.transcript.rawValue, .noPane) { $0.settings.transcriptDisplayMode = try $1.settingChoice(TranscriptDisplayMode.self) }
        case .mainWindowAlwaysOnTop: .bool(false, .noPane)
        case .pinnedModel: .string("", .noPane)
        case .modelKeepLoaded: .string(ModelKeepLoaded.tenMinutes.rawValue, .noPane)
        case .liveComputeUnits: .string(LiveComputeUnits.neuralEngine.rawValue, .noPane)
        case .liveCaptionsFontSize: .double(22, .pane(.liveCaptions))
        case .liveCaptionsOpacity: .double(1, .pane(.liveCaptions))
        case .presenterFontSize: .double(96, .noPane)
        case .introductionComplete: .bool(false, .noPane) { model, value in
            model.defaults.set(try value.settingBool(), for: .introductionComplete)
            model.introduction.reloadFromDefaults()
        }
        case .modelOfferDeclined: .bool(false, .noPane) { $0.modelDownload.setOfferDeclined(try $1.settingBool()) }
        case .summaryOptions: .owner(.noPane)
        case .autostartSummary: .bool(false, .noPane) { $0.settings.autostartSummary = try $1.settingBool() }
        case .libraryGroupsByDate: .bool(true, .noPane) { $0.settings.libraryGroupsByDate = try $1.settingBool() }
        case .librarySortOrder:
            .string(LibrarySortOrder.newest.rawValue, .noPane) { $0.settings.librarySortOrder = try $1.settingChoice(LibrarySortOrder.self) }
        case .libraryLayout:
            .string(LibraryLayout.list.rawValue, .noPane) { $0.settings.libraryLayout = try $1.settingChoice(LibraryLayout.self) }
        case .lastRecordSource: .string(AppModel.RecordSource.microphone.rawValue, .noPane)
        case .queueSaveToFolder: .string("", .noPane)
        case .shortcutsSidebarCollapsed: .owner(.noPane)

        case .recordingPillOrigin: .owner(.dragSpot(resetBy: nil))
        case .liveTranscriptPanelClosed: .bool(false, .notBackedUp) { $0.defaults.set(try $1.settingBool(), for: .liveTranscriptPanelClosed) }
        case .liveTranscriptKeepOnTop: .bool(true, .notBackedUp) { $0.defaults.set(try $1.settingBool(), for: .liveTranscriptKeepOnTop) }
        case .scratchpadKeepOnTop: .bool(true, .notBackedUp) { $0.settings.scratchpadKeepOnTop = try $1.settingBool() }
        case .dictationHUDSpots: .owner(.dragSpot(resetBy: .dictation))

        case .inspectorDetailsExpanded: .bool(false, .notBackedUp) { $0.defaults.set(try $1.settingBool(), for: .inspectorDetailsExpanded) }
        case .inspectorInsightsExpanded: .bool(false, .notBackedUp) { $0.defaults.set(try $1.settingBool(), for: .inspectorInsightsExpanded) }
        case .settingsParts: .string("{}", .notBackedUp)
        case .lastFindQuery: .string("", .notBackedUp)
        case .recentFiles: .string("[]", .notBackedUp)
        }
    }

    private static var bridgeEnabledByDefault: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }
}

extension SettingKey {
    var defaultBool: Bool {
        guard case .bool(let value) = descriptor.kind else { preconditionFailure("\(rawValue) has no Bool default") }
        return value
    }

    var defaultInt: Int {
        guard case .int(let value) = descriptor.kind else { preconditionFailure("\(rawValue) has no Int default") }
        return value
    }

    var defaultDouble: Double {
        guard case .double(let value) = descriptor.kind else { preconditionFailure("\(rawValue) has no Double default") }
        return value
    }

    var defaultString: String {
        guard case .string(let value) = descriptor.kind else { preconditionFailure("\(rawValue) has no String default") }
        return value
    }
}

extension SettingKey {
    /// Each pane's keys, in table order.
    static let keysByPane: [SettingsPaneScope: [String]] = {
        var byPane: [SettingsPaneScope: [String]] = [:]
        for key in allCases {
            guard case .pane(let pane, let also) = key.descriptor.home else { continue }
            byPane[pane, default: []].append(key.rawValue)
            if let also { byPane[also, default: []].append(key.rawValue) }
        }
        return byPane
    }()

    static let noPaneKeys: [String] = allCases.filter {
        if case .noPane = $0.descriptor.home { true } else { false }
    }.map(\.rawValue)

    static let dragSpotKeys: [String] = allCases.filter {
        if case .dragSpot = $0.descriptor.home { true } else { false }
    }.map(\.rawValue)

    /// The keys a backup holds, sorted.
    static let backedUpKeys: [String] = allCases.filter {
        switch $0.descriptor.home {
        case .pane, .noPane: !thisMacOnly.contains($0) && !onlyItsSwitchTurnsOn.contains($0)
        case .dragSpot, .notBackedUp: false
        }
    }.map(\.rawValue).sorted()

    /// Settings that name this Mac's hardware: a backup restored on another Mac would point at a device it doesn't have.
    static let thisMacOnly: Set<SettingKey> = [.inputDeviceUID, .inputDeviceOrder]

    /// Settings that delete what people keep: only their control in Settings turns them on, after its question, so no backup carries them and the bridge can't write them.
    static let onlyItsSwitchTurnsOn: Set<SettingKey> = [.removesTranscribedAudio, .audioRetentionDays]

    /// The keys a pane's Reset leaves alone: the lists people make.
    static let paneResetSurvivors: Set<String> = Set(allCases.filter(\.descriptor.survivesPaneReset).map(\.rawValue))

    /// The keys the bridge can write.
    static let bridgeWritableKeys: Set<String> = Set(allCases.filter { $0.descriptor.bridge != nil }.map(\.rawValue))

    static func dragSpots(resetBy pane: SettingsPaneScope) -> [String] {
        allCases.filter {
            if case .dragSpot(let resetter) = $0.descriptor.home { resetter == pane } else { false }
        }.map(\.rawValue)
    }
}

extension UserDefaults {
    func bool(_ key: SettingKey) -> Bool {
        object(forKey: key.rawValue) == nil ? key.defaultBool : bool(forKey: key.rawValue)
    }

    func int(_ key: SettingKey) -> Int {
        object(forKey: key.rawValue) == nil ? key.defaultInt : integer(forKey: key.rawValue)
    }

    func double(_ key: SettingKey) -> Double {
        object(forKey: key.rawValue) == nil ? key.defaultDouble : double(forKey: key.rawValue)
    }

    func string(_ key: SettingKey) -> String {
        string(forKey: key.rawValue) ?? key.defaultString
    }

    func set(_ value: Bool, for key: SettingKey) {
        set(value, forKey: key.rawValue)
    }

    func set(_ value: Int, for key: SettingKey) {
        set(value, forKey: key.rawValue)
    }

    func set(_ value: Double, for key: SettingKey) {
        set(value, forKey: key.rawValue)
    }

    func set(_ value: Any?, for key: SettingKey) {
        set(value, forKey: key.rawValue)
    }

    func removeObject(for key: SettingKey) {
        removeObject(forKey: key.rawValue)
    }

    func storedJSON<T: Decodable>(_ type: T.Type, for key: SettingKey) -> StoredJSON<T> {
        storedJSON(type, forKey: key.rawValue)
    }

    func readJSON<T: Decodable>(_ type: T.Type, for key: SettingKey) -> T? {
        readJSON(type, forKey: key.rawValue)
    }

    func writeJSON<T: Codable>(_ value: T, for key: SettingKey) {
        writeJSON(value, forKey: key.rawValue)
    }
}
