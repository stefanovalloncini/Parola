import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Settings table")
struct SettingsTableTests {

    private enum Scalar: Equatable {
        case bool(Bool)
        case int(Int)
        case double(Double)
        case string(String)
    }

    private static func scalar(in defaults: UserDefaults, _ key: String) -> Scalar? {
        guard let object = defaults.object(forKey: key) else { return nil }
        if let number = object as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            return CFNumberIsFloatType(number) ? .double(number.doubleValue) : .int(number.intValue)
        }
        return (object as? String).map(Scalar.string)
    }

    private static let tableKeys = [
        "useStreaming", "karaokeHighlight", "seekOnDoubleClick", "generateCardMetadata", "showAITitles", "showAISummaries",
        "customTitlePrompt", "customSummaryPrompt", "openEntriesInNewWindow", "playSoundWhenFinished",
        "notifyWhenFinished", "notifyWhenFinishedMinutes", "appVisibilityMode", "duplicateImportPolicy", "severalFilesPolicy", "showTips",
        "removesTranscribedAudio", "audioRetentionDays",
        "showTitlesInWidgets",
        "appTheme", "monospacedTimestamps", "serifTranscript", "showTranscriptTimestamps", "showTimestampMilliseconds",
        "videoCaptionSize", "videoCaptionSpeakerNames", "appAccentColor", "themeIsCustom", "themeCustomPaletteJSON",
        "watchedFolders",
        "meetingDetectorEnabled", "meetingAutoRecord", "meetingAutoStop", "meetingCaptureAppOnly", "meetingRecordsMicrophone",
        "meetingLiveTranscript", "meetingTitlesFromCalendar", "meetingSpeakersFromCalendar", "upcomingMeetingsFromCalendar",
        "micHotkeyEnabled", "micHotkeyKeyCode", "micHotkeyModifiers",
        "captionsHotkeyEnabled", "captionsHotkeyKeyCode", "captionsHotkeyModifiers",
        "scratchpadHotkeyEnabled", "scratchpadHotkeyKeyCode", "scratchpadHotkeyModifiers",
        "pauseHotkeyEnabled", "pauseHotkeyKeyCode", "pauseHotkeyModifiers",
        "markerHotkeyEnabled", "markerHotkeyKeyCode", "markerHotkeyModifiers",
        "muteHotkeyEnabled", "muteHotkeyKeyCode", "muteHotkeyModifiers",
        "dictationEnabled", "dictationModeRaw", "dictationModel", "dictationKeyCode", "dictationKeyModifiers", "dictationMouseButton", "dictationCancelKeyCode", "dictationCancelKeyModifiers", "dictationEditKeyCode", "dictationEditKeyModifiers", "dictationQuestionKeyCode", "dictationQuestionKeyModifiers", "dictationTranslateKeyCode", "dictationTranslateKeyModifiers", "dictationTranslateTarget", "dictationIndicatorStyleRaw",
        "dictationCleanupPromptID", "dictationPerAppOverridesJSON", "dictationHudOpacity", "dictationStripSelfCorrections", "dictationSpokenPunctuation",
        "dictationPasteDelayMs", "dictationMatchesKeyboardLanguage", "dictationSounds", "dictationPressesReturn", "dictationEndWordSends", "dictationContextSelection", "dictationContextClipboard", "dictationContextScreen", "dictationContextField", "dictationContextFieldOnline",
        "dictationHistoryEnabled", "dictationHistoryRetentionRaw", "dictationHistoryKeepsAudio",
        "libraryShortcuts", "shortcutsInSidebar", "shortcutsOnLibraryPage", "hiddenRecordApps",
        "inputDeviceUID", "inputDeviceOrder", "recordingMaxMinutes", "recordingCountInSeconds", "recordingStopAction", "autoMuteWhileRecording",
        "autoPauseMediaWhileRecording", "showRecordingStatusItem", "showRecordingPill", "markerLabels",
        "liveCaptionsTranslateTarget", "liveCaptionsSource", "liveTextModel",
        "snippets", "dictationCorrectionsEnabled", "learnsFromFixes", "wordRules", "correctionRules", "learnedWordsRejected",
        "translate", "translationSideBySide", "autoTranslate", "autoTranslateTarget", "autoTranslateTakes", "autoTranslateEngine", "autoTranslateRules",
        "readAloudVoices", "readAloudRate",
        "showMostUsedPeople", "voiceRecognitionEnabled", "suggestSpeakerNames",
        "selectedModel", "selectedLanguageRaw", "expectedSpeakersRaw", "pausePlayerOnAppHidden", "initialPrompt",
        "wordTimestamps", "removeHesitations", "joinSentences", "removeRepeatedLines", "removeLeadingDashes", "maximumSegmentLength", "diarize", "diarizeFiles", "diarizeMicrophone", "diarizeSystemAudio",
        "whisperChunksAtPauses", "whisperTemperature", "whisperSamplingCandidates", "cloudTranscriptionService",
        "ignoredSegmentRules", "findReplaceRules",
        "exportPresets", "subtitleCaptionLength", "markdownTimestamps", "txtExportTimestamps", "htmlExportTheme",
        "hidesPersonalData", "personalDataLeftKinds", "personalDataWords",
        "batchExportPresets", "batchExportFormats", "batchExportToSourceFolder", "batchExportIncludeTimestamps",
        "batchExportFormatOptions",
        "autoExportRules", "autoExportFolder", "autoExportRecording", "autoExportSummary", "autoExportDocument",
        "destinations",
        "aiServices", "languageModelSelection", "remoteAIAcknowledged", "parola.userPrivacyMode", "hidesPersonalDataOnline",
        "automationBridgeEnabled", "keepsToolTranscripts",
        "sparkleAutomatic", "SUAutomaticallyUpdate",
        "burnFontSize", "burnTextColor", "burnOutline", "subtitleFPS", "skipSilences", "playbackRate", "showSubtitleQC", "hidesVideo",
        "transcriptTextSizeStep", "transcriptDisplayMode", "mainWindowAlwaysOnTop", "pinnedModel", "modelKeepLoaded", "liveComputeUnits",
        "liveCaptions.fontSize", "liveCaptions.opacity", "presenter.fontSize",
        "introductionComplete", "modelOfferDeclined", "summaryOptions", "autostartSummary", "libraryGroupsByDate", "librarySortOrder", "libraryLayout", "lastRecordSource", "queueSaveToFolder",
        "shortcutsSidebarCollapsed",
        "recordingPillOrigin", "dictationHUDSpots",
        "inspectorDetailsExpanded", "inspectorInsightsExpanded", "settingsParts", "lastFindQuery", "recentFiles",
        "liveTranscriptPanelClosed", "liveTranscriptKeepOnTop", "scratchpadKeepOnTop",
    ]

    private static let neverExported: Set<String> = [
        "recordingPillOrigin", "dictationHUDSpots",
        "inspectorDetailsExpanded", "inspectorInsightsExpanded", "settingsParts", "lastFindQuery", "recentFiles",
        "liveTranscriptPanelClosed", "liveTranscriptKeepOnTop", "scratchpadKeepOnTop", "inputDeviceUID", "inputDeviceOrder",
        "removesTranscribedAudio", "audioRetentionDays",
    ]

    private static let keptOutsideTheTable = [
        "didMigrateSlateAccentToSage", "didKeepF5DictationKey", "didMoveToWordList", "showMenuBarExtra", "hasSeenWelcome",
        "parola.modelsStoragePath", "readAloudVoiceSpeeds", "readAloudSupertonicAcknowledged",
        "inspectorVisible", "inspectorForcedAtNarrowWidth", "sidebarFoldedByTake", "batch.exportPaneVisible", "chat.searchExpanded",
        "tips",
    ]

    private static let defaultsKeys: [SettingsPaneScope: [String]] = [
        .general: [
            "useStreaming", "karaokeHighlight", "seekOnDoubleClick", "generateCardMetadata", "showAITitles", "showAISummaries",
            "customTitlePrompt", "customSummaryPrompt", "openEntriesInNewWindow", "playSoundWhenFinished",
            "notifyWhenFinished", "notifyWhenFinishedMinutes", "appVisibilityMode", "duplicateImportPolicy", "severalFilesPolicy", "showTips",
            "removesTranscribedAudio", "audioRetentionDays",
            "showTitlesInWidgets",
        ],
        .customization: [
            "appTheme", "monospacedTimestamps", "serifTranscript", "showTranscriptTimestamps", "showTimestampMilliseconds",
            "videoCaptionSize", "videoCaptionSpeakerNames", "appAccentColor", "themeIsCustom", "themeCustomPaletteJSON",
        ],
        .watchedFolders: ["watchedFolders"],
        .recordMeetings: [
            "meetingDetectorEnabled", "meetingAutoRecord", "meetingAutoStop", "meetingCaptureAppOnly", "meetingRecordsMicrophone",
            "meetingLiveTranscript", "meetingTitlesFromCalendar", "meetingSpeakersFromCalendar", "upcomingMeetingsFromCalendar", "liveTextModel",
        ],
        .shortcuts: [
            "micHotkeyEnabled", "micHotkeyKeyCode", "micHotkeyModifiers",
            "captionsHotkeyEnabled", "captionsHotkeyKeyCode", "captionsHotkeyModifiers",
        "scratchpadHotkeyEnabled", "scratchpadHotkeyKeyCode", "scratchpadHotkeyModifiers",
        "pauseHotkeyEnabled", "pauseHotkeyKeyCode", "pauseHotkeyModifiers",
        "markerHotkeyEnabled", "markerHotkeyKeyCode", "markerHotkeyModifiers",
        "muteHotkeyEnabled", "muteHotkeyKeyCode", "muteHotkeyModifiers",
            "dictationKeyCode", "dictationKeyModifiers", "dictationMouseButton", "dictationCancelKeyCode", "dictationCancelKeyModifiers", "dictationEditKeyCode", "dictationEditKeyModifiers", "dictationQuestionKeyCode", "dictationQuestionKeyModifiers", "dictationTranslateKeyCode", "dictationTranslateKeyModifiers", "dictationTranslateTarget",
            "libraryShortcuts", "shortcutsInSidebar", "shortcutsOnLibraryPage", "hiddenRecordApps",
        ],
        .microphone: [
            "inputDeviceUID", "inputDeviceOrder", "recordingMaxMinutes", "recordingCountInSeconds", "recordingStopAction", "autoMuteWhileRecording",
            "autoPauseMediaWhileRecording", "showRecordingStatusItem", "showRecordingPill", "markerLabels",
        ],
        .liveCaptions: ["liveCaptionsTranslateTarget", "liveCaptionsSource", "liveTextModel", "liveCaptions.fontSize", "liveCaptions.opacity"],
        .dictation: [
            "dictationEnabled", "dictationModeRaw", "dictationModel", "dictationKeyCode", "dictationKeyModifiers", "dictationIndicatorStyleRaw",
            "dictationCleanupPromptID", "dictationPerAppOverridesJSON", "dictationHudOpacity", "dictationStripSelfCorrections", "dictationSpokenPunctuation",
            "dictationPasteDelayMs", "dictationMatchesKeyboardLanguage", "dictationSounds", "dictationPressesReturn", "dictationEndWordSends", "dictationContextSelection", "dictationContextClipboard", "dictationContextScreen", "dictationContextField", "dictationContextFieldOnline",
        "dictationHistoryEnabled", "dictationHistoryRetentionRaw", "dictationHistoryKeepsAudio",
        ],
        .snippets: ["snippets"],
        .words: ["dictationCorrectionsEnabled", "learnsFromFixes", "wordRules", "correctionRules", "learnedWordsRejected", "findReplaceRules"],
        .translation: ["translate", "translationSideBySide", "autoTranslate", "autoTranslateTarget", "autoTranslateTakes", "autoTranslateEngine", "autoTranslateRules"],
        .readAloud: ["readAloudVoices", "readAloudRate"],
        .people: ["showMostUsedPeople", "voiceRecognitionEnabled", "suggestSpeakerNames"],
        .transcriptionDefaults: [
            "selectedModel", "selectedLanguageRaw", "expectedSpeakersRaw", "pausePlayerOnAppHidden", "initialPrompt",
            "wordTimestamps", "removeHesitations", "joinSentences", "removeRepeatedLines", "removeLeadingDashes", "maximumSegmentLength", "diarize", "diarizeFiles", "diarizeMicrophone", "diarizeSystemAudio",
            "whisperChunksAtPauses", "whisperTemperature", "whisperSamplingCandidates", "cloudTranscriptionService",
        ],
        .ignoredSegments: ["ignoredSegmentRules"],
        .exportFormats: [
            "exportPresets", "subtitleCaptionLength", "markdownTimestamps", "txtExportTimestamps", "htmlExportTheme",
            "hidesPersonalData", "personalDataLeftKinds", "personalDataWords",
        ],
        .batchExport: [
            "batchExportPresets", "batchExportFormats", "batchExportToSourceFolder", "batchExportIncludeTimestamps",
            "batchExportFormatOptions",
        ],
        .autoExport: ["autoExportRules", "autoExportFolder", "autoExportRecording", "autoExportSummary", "autoExportDocument"],
        .sendTo: ["destinations"],
        .integrations: [],
        .aiServices: ["aiServices", "languageModelSelection", "remoteAIAcknowledged", "parola.userPrivacyMode", "hidesPersonalDataOnline"],
        .prompts: [],
        .automation: ["automationBridgeEnabled", "keepsToolTranscripts"],
        .updates: ["sparkleAutomatic", "SUAutomaticallyUpdate"],
        .advanced: [],
    ]

    /// Only the panes whose Reset clears something other than all they show; every other pane resets what it shows.
    private static let resetKeysThatDiffer: [SettingsPaneScope: [String]] = [
        .watchedFolders: [],
        .microphone: [
            "inputDeviceUID", "inputDeviceOrder", "recordingMaxMinutes", "recordingCountInSeconds", "recordingStopAction", "autoMuteWhileRecording",
            "autoPauseMediaWhileRecording", "showRecordingStatusItem", "showRecordingPill",
        ],
        .dictation: [
            "dictationEnabled", "dictationModeRaw", "dictationModel", "dictationKeyCode", "dictationKeyModifiers", "dictationIndicatorStyleRaw",
            "dictationCleanupPromptID", "dictationHudOpacity", "dictationStripSelfCorrections", "dictationSpokenPunctuation", "dictationPasteDelayMs",
            "dictationMatchesKeyboardLanguage", "dictationSounds", "dictationPressesReturn", "dictationEndWordSends", "dictationContextSelection", "dictationContextClipboard", "dictationContextScreen", "dictationContextField", "dictationContextFieldOnline", "dictationHistoryEnabled", "dictationHistoryRetentionRaw", "dictationHistoryKeepsAudio", "dictationHUDSpots",
        ],
        .snippets: [],
        .words: ["dictationCorrectionsEnabled", "learnsFromFixes"],
        .translation: ["translate", "translationSideBySide", "autoTranslate", "autoTranslateTarget", "autoTranslateTakes", "autoTranslateEngine"],
        .exportFormats: [
            "subtitleCaptionLength", "markdownTimestamps", "txtExportTimestamps", "htmlExportTheme", "hidesPersonalData", "personalDataLeftKinds",
        ],
        .autoExport: ["autoExportRecording", "autoExportSummary", "autoExportDocument"],
        .sendTo: [],
        .aiServices: ["languageModelSelection", "remoteAIAcknowledged", "parola.userPrivacyMode", "hidesPersonalDataOnline"],
    ]

    private static let unscopedKeys = [
        "burnFontSize", "burnTextColor", "burnOutline", "subtitleFPS", "skipSilences", "playbackRate", "showSubtitleQC", "hidesVideo",
        "transcriptTextSizeStep", "transcriptDisplayMode", "mainWindowAlwaysOnTop", "pinnedModel", "modelKeepLoaded", "liveComputeUnits",
        "presenter.fontSize",
        "introductionComplete", "modelOfferDeclined", "summaryOptions", "autostartSummary", "libraryGroupsByDate", "librarySortOrder", "libraryLayout", "lastRecordSource", "queueSaveToFolder",
        "shortcutsSidebarCollapsed",
    ]

    private static let dragSpotKeys = ["recordingPillOrigin", "dictationHUDSpots"]

    private static let writableKeys: Set<String> = [
        "useStreaming", "wordTimestamps", "karaokeHighlight", "seekOnDoubleClick", "initialPrompt",
        "diarize", "removeHesitations", "joinSentences", "removeRepeatedLines", "removeLeadingDashes", "maximumSegmentLength", "dictationMatchesKeyboardLanguage", "dictationSounds", "dictationHistoryEnabled", "dictationHistoryRetentionRaw", "dictationHistoryKeepsAudio", "selectedModel", "selectedLanguageRaw",
        "translate", "dictationEnabled", "appTheme", "monospacedTimestamps", "serifTranscript",
        "showTranscriptTimestamps", "showTimestampMilliseconds", "videoCaptionSize", "videoCaptionSpeakerNames",
        "dictationCleanupPromptID", "dictationPerAppOverridesJSON", "dictationTranslateTarget",
        "meetingDetectorEnabled", "meetingAutoRecord", "meetingAutoStop", "dictationModeRaw", "dictationModel", "dictationKeyCode",
        "dictationIndicatorStyleRaw",
        "transcriptDisplayMode", "transcriptTextSizeStep", "generateCardMetadata", "showAITitles", "showAISummaries",
        "customTitlePrompt", "customSummaryPrompt", "appAccentColor",
        "inspectorDetailsExpanded", "inspectorInsightsExpanded", "introductionComplete", "modelOfferDeclined", "autostartSummary",
        "translationSideBySide", "remoteAIAcknowledged", "showMostUsedPeople", "voiceRecognitionEnabled", "suggestSpeakerNames",
        "openEntriesInNewWindow", "playSoundWhenFinished", "notifyWhenFinished", "notifyWhenFinishedMinutes", "appVisibilityMode",
        "duplicateImportPolicy", "severalFilesPolicy", "libraryGroupsByDate", "librarySortOrder", "libraryLayout", "recordingStopAction",
        "showRecordingStatusItem", "showRecordingPill", "meetingRecordsMicrophone", "meetingLiveTranscript", "liveTextModel",
        "liveTranscriptPanelClosed", "liveTranscriptKeepOnTop", "scratchpadKeepOnTop", "readAloudRate", "readAloudVoices",
        "autoExportRecording", "autoExportSummary", "autoExportDocument", "liveCaptionsTranslateTarget",
        "autoTranslate", "autoTranslateTarget", "autoTranslateTakes", "autoTranslateEngine", "autoTranslateRules",
        "dictationSpokenPunctuation", "dictationCorrectionsEnabled", "learnsFromFixes",
        "diarizeFiles", "diarizeMicrophone", "diarizeSystemAudio",
    ]

    @Test("the settings lists stay as they were")
    func listsStayAsTheyWere() {
        #expect(Self.defaultsKeys.count == SettingsPaneScope.allCases.count)
        for scope in SettingsPaneScope.allCases {
            let shown = Self.defaultsKeys[scope]
            #expect(scope.defaultsKeys == shown, "\(scope.rawValue) shows a different set of keys")
            let cleared = Self.resetKeysThatDiffer[scope] ?? shown
            #expect(scope.resetKeys(features: .all) == cleared, "\(scope.rawValue) resets a different set of keys")
        }

        let meetingsOnly = FeatureSet(enabled: [.meetings])
        #expect(
            SettingsPaneScope.recordMeetings.defaultsKeys(features: meetingsOnly)
                == ["meetingDetectorEnabled", "meetingAutoRecord", "meetingAutoStop", "meetingCaptureAppOnly", "meetingRecordsMicrophone", "meetingLiveTranscript", "meetingTitlesFromCalendar", "meetingSpeakersFromCalendar", "upcomingMeetingsFromCalendar", "liveTextModel", "showRecordingStatusItem", "showRecordingPill", "markerLabels"]
        )
        #expect(UnscopedSettingsKeys.all == Self.unscopedKeys)
        #expect(UnscopedSettingsKeys.dragSpots == Self.dragSpotKeys)
        #expect(ParolaAutomationServer.writableSettingKeys == Self.writableKeys)
        #expect(ManagedConfiguration.userPrivacyModeKey == "parola.userPrivacyMode")

        let expected = Set(Self.tableKeys).subtracting(Self.neverExported)
        #expect(Self.tableKeys.count == 212)
        #expect(expected.count == 198)

        let defaults = temporaryDefaults()
        for key in Self.tableKeys + Self.keptOutsideTheTable {
            defaults.set("sentinel", forKey: key)
        }
        let exported = Set(SettingsExportService.exportPayload(defaults: defaults).keys)

        #expect(exported.subtracting(expected).sorted() == [], "a key joined the backup")
        #expect(expected.subtracting(exported).sorted() == [], "a key fell out of the backup")
    }

    private static let launchStoresScalars: [String: Scalar] = {
        var stored: [String: Scalar] = [
            "useStreaming": .bool(true),
            "karaokeHighlight": .bool(true),
            "seekOnDoubleClick": .bool(false),
            "generateCardMetadata": .bool(true),
            "showAISummaries": .bool(true),
            "customTitlePrompt": .string(""),
            "customSummaryPrompt": .string(""),
            "openEntriesInNewWindow": .bool(false),
            "playSoundWhenFinished": .bool(false),
            "notifyWhenFinished": .bool(true),
            "notifyWhenFinishedMinutes": .int(5),
            "appVisibilityMode": .string("dockAndMenuBar"),
            "duplicateImportPolicy": .string("alwaysAsk"),
            "severalFilesPolicy": .string("addToQueue"),
            "removesTranscribedAudio": .bool(false),
            "audioRetentionDays": .int(0),
            "appTheme": .string("system"),
            "monospacedTimestamps": .bool(true),
            "serifTranscript": .bool(false),
            "showTranscriptTimestamps": .bool(true),
            "showTimestampMilliseconds": .bool(false),
            "appAccentColor": .string("sage"),
            "themeIsCustom": .bool(false),
            "themeCustomPaletteJSON": .string(""),
            "meetingAutoRecord": .bool(false),
            "meetingAutoStop": .bool(false),
            "meetingCaptureAppOnly": .bool(false),
            "meetingRecordsMicrophone": .bool(true),
            "meetingLiveTranscript": .bool(true),
            "meetingTitlesFromCalendar": .bool(false),
            "meetingSpeakersFromCalendar": .bool(false),
            "upcomingMeetingsFromCalendar": .bool(false),
            "micHotkeyEnabled": .bool(false),
            "micHotkeyKeyCode": .int(15),
            "micHotkeyModifiers": .int(786721),
            "captionsHotkeyEnabled": .bool(false),
            "captionsHotkeyKeyCode": .int(37),
            "captionsHotkeyModifiers": .int(786432),
            "scratchpadHotkeyEnabled": .bool(false),
            "scratchpadHotkeyKeyCode": .int(1),
            "scratchpadHotkeyModifiers": .int(786432),
            "pauseHotkeyEnabled": .bool(false),
            "pauseHotkeyKeyCode": .int(-1),
            "pauseHotkeyModifiers": .int(0),
            "markerHotkeyEnabled": .bool(false),
            "markerHotkeyKeyCode": .int(-1),
            "markerHotkeyModifiers": .int(0),
            "muteHotkeyEnabled": .bool(false),
            "muteHotkeyKeyCode": .int(-1),
            "muteHotkeyModifiers": .int(0),
            "dictationEnabled": .bool(false),
            "dictationModeRaw": .string("pushToTalk"),
            "dictationModel": .string(""),
            "dictationIndicatorStyleRaw": .string("nearField"),
            "dictationCleanupPromptID": .string(""),
            "dictationPerAppOverridesJSON": .string("{}"),
            "dictationHudOpacity": .double(1),
            "dictationStripSelfCorrections": .bool(false),
            "dictationSpokenPunctuation": .string(""),
            "dictationPasteDelayMs": .int(0),
            "dictationMatchesKeyboardLanguage": .bool(false),
            "dictationSounds": .bool(false),
            "dictationPressesReturn": .bool(false),
            "dictationEndWordSends": .bool(false),
            "dictationContextSelection": .bool(false),
            "dictationContextClipboard": .bool(false),
            "dictationContextScreen": .bool(false),
            "dictationContextField": .bool(true),
            "dictationContextFieldOnline": .bool(false),
            "dictationHistoryEnabled": .bool(true),
            "dictationHistoryRetentionRaw": .string("thirtyDays"),
            "dictationHistoryKeepsAudio": .bool(true),
            "inputDeviceUID": .string(""),
            "recordingMaxMinutes": .int(0),
            "recordingCountInSeconds": .int(0),
            "recordingStopAction": .string("transcribe"),
            "autoMuteWhileRecording": .bool(false),
            "autoPauseMediaWhileRecording": .bool(false),
            "showRecordingStatusItem": .bool(true),
            "showRecordingPill": .bool(true),
            "liveCaptionsTranslateTarget": .string(""),
            "liveCaptionsSource": .string("microphone"),
            "liveTextModel": .string(""),
            "liveTranscriptPanelClosed": .bool(false),
            "liveTranscriptKeepOnTop": .bool(true),
            "scratchpadKeepOnTop": .bool(true),
            "dictationCorrectionsEnabled": .bool(true),
            "learnsFromFixes": .bool(true),
            "translate": .bool(false),
            "translationSideBySide": .bool(true),
            "autoTranslate": .bool(false),
            "autoTranslateTarget": .string("en"),
            "dictationTranslateTarget": .string("en"),
            "autoTranslateTakes": .string("files,meetings,recordings,watchedFolders,batch"),
            "autoTranslateEngine": .string("apple"),
            "autoTranslateRules": .string("{}"),
            "readAloudRate": .double(1),
            "showMostUsedPeople": .bool(true),
            "voiceRecognitionEnabled": .bool(false),
            "suggestSpeakerNames": .bool(true),
            "selectedLanguageRaw": .string(""),
            "expectedSpeakersRaw": .int(0),
            "pausePlayerOnAppHidden": .bool(false),
            "initialPrompt": .string(""),
            "wordTimestamps": .bool(false),
            "diarize": .bool(false),
            "diarizeFiles": .string(""),
            "diarizeMicrophone": .string(""),
            "diarizeSystemAudio": .string(""),
            "removeHesitations": .bool(false),
            "whisperChunksAtPauses": .bool(true),
            "whisperTemperature": .double(0),
            "whisperSamplingCandidates": .int(5),
            "cloudTranscriptionService": .string(""),
            "joinSentences": .bool(true),
            "removeRepeatedLines": .bool(true),
            "removeLeadingDashes": .bool(false),
            "maximumSegmentLength": .int(0),
            "subtitleCaptionLength": .string("none"),
            "markdownTimestamps": .bool(false),
            "txtExportTimestamps": .bool(false),
            "htmlExportTheme": .string("light"),
            "hidesPersonalData": .bool(false),
            "personalDataLeftKinds": .string(""),
            "personalDataWords": .string(""),
            "hidesPersonalDataOnline": .bool(false),
            "keepsToolTranscripts": .bool(false),
            "autoExportRecording": .bool(false),
            "autoExportSummary": .bool(false),
            "autoExportDocument": .bool(false),
            "parola.userPrivacyMode": .bool(false),
            "sparkleAutomatic": .bool(true),
            "burnFontSize": .string("medium"),
            "burnTextColor": .string("white"),
            "burnOutline": .bool(true),
            "subtitleFPS": .double(30),
            "skipSilences": .bool(false),
            "showSubtitleQC": .bool(false),
            "hidesVideo": .bool(false),
            "transcriptTextSizeStep": .int(0),
            "transcriptDisplayMode": .string("transcript"),
            "mainWindowAlwaysOnTop": .bool(false),
            "pinnedModel": .string(""),
            "modelKeepLoaded": .string("tenMinutes"),
            "liveComputeUnits": .string("neuralEngine"),
            "autostartSummary": .bool(false),
            "libraryGroupsByDate": .bool(true),
            "librarySortOrder": .string("newest"),
            "libraryLayout": .string("list"),
            "lastRecordSource": .string("microphone"),
            "queueSaveToFolder": .string(""),
            "lastFindQuery": .string(""),
            "recentFiles": .string("[]"),
        ]
        #if DEBUG
        stored["automationBridgeEnabled"] = .bool(true)
        #else
        stored["automationBridgeEnabled"] = .bool(false)
        #endif
        return stored
    }()

    private static let launchStoresOwnerKeys = [
        "snippets", "wordRules", "ignoredSegmentRules", "exportPresets",
        "batchExportPresets", "autoExportRules", "destinations", "aiServices", "languageModelSelection", "summaryOptions",
        "inputDeviceOrder", "markerLabels",
    ]

    private static let launchLeavesUnstored = [
        "correctionRules", "learnedWordsRejected", "findReplaceRules", "watchedFolders", "meetingDetectorEnabled", "dictationKeyCode", "dictationKeyModifiers", "dictationMouseButton", "dictationCancelKeyCode", "dictationCancelKeyModifiers", "dictationEditKeyCode", "dictationEditKeyModifiers", "dictationQuestionKeyCode", "dictationQuestionKeyModifiers", "dictationTranslateKeyCode", "dictationTranslateKeyModifiers",
        "libraryShortcuts", "shortcutsInSidebar", "shortcutsOnLibraryPage", "hiddenRecordApps", "readAloudVoices",
        "batchExportFormats", "batchExportToSourceFolder", "batchExportIncludeTimestamps", "batchExportFormatOptions",
        "autoExportFolder", "remoteAIAcknowledged", "playbackRate",
        "liveCaptions.fontSize", "liveCaptions.opacity", "presenter.fontSize",
        "introductionComplete", "modelOfferDeclined", "shortcutsSidebarCollapsed", "recordingPillOrigin", "dictationHUDSpots",
        "inspectorDetailsExpanded", "inspectorInsightsExpanded", "settingsParts", "videoCaptionSize", "videoCaptionSpeakerNames", "showTips",
        "showTitlesInWidgets", "SUAutomaticallyUpdate", "showAITitles",
    ]

    private static let fallbackWhereLaunchStoresNothing: [String: Scalar] = [
        "meetingDetectorEnabled": .bool(true),
        "dictationKeyCode": .int(54),
        "dictationKeyModifiers": .int(0),
        "dictationMouseButton": .int(0),
        "dictationCancelKeyCode": .int(53),
        "dictationCancelKeyModifiers": .int(0),
        "dictationEditKeyCode": .int(-1),
        "dictationEditKeyModifiers": .int(0),
        "dictationQuestionKeyCode": .int(-1),
        "dictationQuestionKeyModifiers": .int(0),
        "dictationTranslateKeyCode": .int(-1),
        "dictationTranslateKeyModifiers": .int(0),
        "shortcutsInSidebar": .bool(true),
        "shortcutsOnLibraryPage": .string("whenSidebarHidden"),
        "hiddenRecordApps": .string(""),
        "batchExportFormats": .string("txt,srt"),
        "batchExportToSourceFolder": .bool(true),
        "batchExportIncludeTimestamps": .bool(false),
        "batchExportFormatOptions": .string("{}"),
        "remoteAIAcknowledged": .bool(false),
        "playbackRate": .double(1),
        "liveCaptions.fontSize": .double(22),
        "liveCaptions.opacity": .double(1),
        "presenter.fontSize": .double(96),
        "introductionComplete": .bool(false),
        "modelOfferDeclined": .bool(false),
        "inspectorDetailsExpanded": .bool(false),
        "inspectorInsightsExpanded": .bool(false),
        "settingsParts": .string("{}"),
        "videoCaptionSize": .string("medium"),
        "videoCaptionSpeakerNames": .bool(false),
        "showTips": .bool(true),
        "showTitlesInWidgets": .bool(true),
        "showAITitles": .bool(true),
        "SUAutomaticallyUpdate": .bool(false),
    ]

    private static func tableDefault(of key: SettingKey) -> Scalar? {
        switch key.descriptor.kind {
        case .bool(let value): .bool(value)
        case .int(let value): .int(value)
        case .double(let value): .double(value)
        case .string(let value): .string(value)
        case .ownerDecoded: nil
        }
    }

    @Test("a fresh launch stores the same defaults")
    func freshLaunchStoresTheSameDefaults() {
        let sorted = (Array(Self.launchStoresScalars.keys) + Self.launchStoresOwnerKeys + Self.launchLeavesUnstored).sorted()
        #expect(sorted == Self.tableKeys.filter { $0 != "selectedModel" }.sorted(), "the three pinned groups must cover every key but selectedModel, once each")

        let defaults = temporaryDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("settings-table"))
        withExtendedLifetime(model) {}

        for (key, expected) in Self.launchStoresScalars {
            #expect(Self.scalar(in: defaults, key) == expected, "\(key) launches with a different value")
        }
        for key in Self.launchStoresOwnerKeys {
            #expect(defaults.object(forKey: key) != nil, "\(key) is no longer stored at launch")
        }
        for key in Self.launchLeavesUnstored {
            #expect(defaults.object(forKey: key) == nil, "\(key) is now stored at launch")
        }

        #expect(SettingKey.allCases.map(\.rawValue) == Self.tableKeys)
        for key in SettingKey.allCases {
            let launched = Self.launchStoresScalars[key.rawValue] ?? Self.fallbackWhereLaunchStoresNothing[key.rawValue]
            #expect(Self.tableDefault(of: key) == launched, "\(key.rawValue) has a different default in the table")
        }
        let ownerKeys = Set(SettingKey.allCases.filter { Self.tableDefault(of: $0) == nil }.map(\.rawValue))
        let unstoredOwners = Self.launchLeavesUnstored.filter { Self.fallbackWhereLaunchStoresNothing[$0] == nil }
        #expect(ownerKeys == Set(Self.launchStoresOwnerKeys + unstoredOwners + ["selectedModel"]))
    }
}
