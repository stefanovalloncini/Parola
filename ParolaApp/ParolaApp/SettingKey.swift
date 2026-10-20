import Foundation
import ParolaCore
import ParolaDictation

/// Every persisted setting, in the order its pane lists it. The raw value is the defaults key.
enum SettingKey: String, CaseIterable, Sendable {
    // MARK: - General
    case useStreaming
    case karaokeHighlight
    case generateCardMetadata
    case showAITitles
    case showAISummaries
    case customTitlePrompt
    case customSummaryPrompt
    case openEntriesInNewWindow
    case playSoundWhenFinished
    case appVisibilityMode
    case duplicateImportPolicy

    // MARK: - Customization
    case appTheme
    case monospacedTimestamps
    case serifTranscript
    case appAccentColor
    case themeIsCustom
    case themeCustomPaletteJSON

    // MARK: - Watched Folders
    case watchedFolders

    // MARK: - Record Meetings
    case meetingDetectorEnabled
    case meetingCaptureAppOnly
    case meetingRecordsMicrophone

    // MARK: - Shortcuts and Dictation
    case micHotkeyEnabled
    case micHotkeyKeyCode
    case micHotkeyModifiers
    case dictationEnabled
    case dictationModeRaw
    case dictationKeyCode
    case dictationKeyModifiers
    case dictationIndicatorStyleRaw
    case dictationCleanupPromptID
    case dictationPerAppOverridesJSON
    case dictationHudOpacity
    case dictationStripSelfCorrections
    case dictationPasteDelayMs
    case dictationContextSelection
    case dictationContextClipboard
    case dictationContextScreen
    case libraryShortcuts
    case shortcutsInSidebar
    case shortcutsOnLibraryPage

    // MARK: - Microphone
    case inputDeviceUID
    case recordingMaxMinutes
    case recordingCountInSeconds
    case autoMuteWhileRecording
    case autoPauseMediaWhileRecording
    case showRecordingStatusItem
    case showRecordingPill

    // MARK: - Live Captions
    case liveCaptionsTranslate
    case liveCaptionsSource

    // MARK: - Snippets, Corrections, Translation
    case snippets
    case correctionRules
    case translate
    case translationSideBySide

    // MARK: - Read Aloud and People
    case readAloudVoices
    case readAloudRate
    case showMostUsedPeople

    // MARK: - Transcription Defaults
    case selectedModel
    case selectedLanguageRaw
    case expectedSpeakersRaw
    case pausePlayerOnAppHidden
    case initialPrompt
    case wordTimestamps
    case diarize

    // MARK: - Ignored Segments and Find & Replace
    case ignoredSegmentRules
    case findReplaceRules

    // MARK: - Export Presets
    case exportPresets
    case subtitleCaptionLength
    case markdownTimestamps
    case txtExportTimestamps
    case htmlExportTheme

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
    case destinations

    // MARK: - AI Services
    case aiServices
    case languageModelSelection
    case remoteAIAcknowledged
    case userPrivacyMode = "parola.userPrivacyMode"

    // MARK: - Automation and Updates
    case automationBridgeEnabled
    case sparkleChannel
    case sparkleAutomatic

    // MARK: - No pane
    case burnFontSize
    case burnTextColor
    case burnOutline
    case subtitleFPS
    case skipSilences
    case playbackRate
    case showSubtitleQC
    case transcriptCompact
    case transcriptDisplayMode
    case mainWindowAlwaysOnTop
    case pinnedModel
    case liveCaptionsFontSize = "liveCaptions.fontSize"
    case liveCaptionsOpacity = "liveCaptions.opacity"
    case presenterFontSize = "presenter.fontSize"
    case introductionComplete
    case summaryOptions
    case autostartSummary
    case libraryGroupsByDate
    case lastRecordSource
    case shortcutsSidebarCollapsed

    // MARK: - Drag spots
    case recordingPillOrigin
    case dictationHUDSpots

    // MARK: - Not backed up
    case inspectorDetailsExpanded
    case inspectorInsightsExpanded
    case lastFindQuery
    case recentFiles
}

struct SettingDescriptor: Sendable {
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

    static func bool(_ fallback: Bool, _ home: Home) -> SettingDescriptor {
        SettingDescriptor(kind: .bool(fallback), home: home, survivesPaneReset: false)
    }

    static func int(_ fallback: Int, _ home: Home) -> SettingDescriptor {
        SettingDescriptor(kind: .int(fallback), home: home, survivesPaneReset: false)
    }

    static func double(_ fallback: Double, _ home: Home) -> SettingDescriptor {
        SettingDescriptor(kind: .double(fallback), home: home, survivesPaneReset: false)
    }

    static func string(_ fallback: String, _ home: Home, survives: Bool = false) -> SettingDescriptor {
        SettingDescriptor(kind: .string(fallback), home: home, survivesPaneReset: survives)
    }

    static func owner(_ home: Home, survives: Bool = false) -> SettingDescriptor {
        SettingDescriptor(kind: .ownerDecoded, home: home, survivesPaneReset: survives)
    }
}

extension SettingKey {
    var descriptor: SettingDescriptor {
        switch self {
        case .useStreaming: .bool(true, .pane(.general))
        case .karaokeHighlight: .bool(true, .pane(.general))
        case .generateCardMetadata: .bool(true, .pane(.general))
        case .showAITitles: .bool(true, .pane(.general))
        case .showAISummaries: .bool(true, .pane(.general))
        case .customTitlePrompt: .string("", .pane(.general))
        case .customSummaryPrompt: .string("", .pane(.general))
        case .openEntriesInNewWindow: .bool(false, .pane(.general))
        case .playSoundWhenFinished: .bool(false, .pane(.general))
        case .appVisibilityMode: .string(AppVisibilityMode.dockAndMenuBar.rawValue, .pane(.general))
        case .duplicateImportPolicy: .string(DuplicateImportPolicy.alwaysAsk.rawValue, .pane(.general))

        case .appTheme: .string("system", .pane(.customization))
        case .monospacedTimestamps: .bool(true, .pane(.customization))
        case .serifTranscript: .bool(false, .pane(.customization))
        case .appAccentColor: .string(ThemePreset.defaultPreset.rawValue, .pane(.customization))
        case .themeIsCustom: .bool(false, .pane(.customization))
        case .themeCustomPaletteJSON: .string("", .pane(.customization))

        case .watchedFolders: .owner(.pane(.watchedFolders), survives: true)

        case .meetingDetectorEnabled: .bool(true, .pane(.recordMeetings))
        case .meetingCaptureAppOnly: .bool(false, .pane(.recordMeetings))
        case .meetingRecordsMicrophone: .bool(true, .pane(.recordMeetings))

        case .micHotkeyEnabled: .bool(false, .pane(.shortcuts))
        case .micHotkeyKeyCode: .int(15, .pane(.shortcuts))
        case .micHotkeyModifiers: .int(786721, .pane(.shortcuts))
        case .dictationEnabled: .bool(false, .pane(.dictation))
        case .dictationModeRaw: .string(DictationMode.pushToTalk.rawValue, .pane(.dictation))
        case .dictationKeyCode: .int(96, .pane(.dictation, also: .shortcuts))
        case .dictationKeyModifiers: .int(0, .pane(.dictation, also: .shortcuts))
        case .dictationIndicatorStyleRaw: .string(DictationIndicatorStyle.nearField.rawValue, .pane(.dictation))
        case .dictationCleanupPromptID: .string("", .pane(.dictation))
        case .dictationPerAppOverridesJSON: .string("{}", .pane(.dictation), survives: true)
        case .dictationHudOpacity: .double(1, .pane(.dictation))
        case .dictationStripSelfCorrections: .bool(false, .pane(.dictation))
        case .dictationPasteDelayMs: .int(0, .pane(.dictation))
        case .dictationContextSelection: .bool(false, .pane(.dictation))
        case .dictationContextClipboard: .bool(false, .pane(.dictation))
        case .dictationContextScreen: .bool(false, .pane(.dictation))
        case .libraryShortcuts: .owner(.pane(.shortcuts))
        case .shortcutsInSidebar: .bool(true, .pane(.shortcuts))
        case .shortcutsOnLibraryPage: .string(LibraryPageShortcuts.whenSidebarHidden.rawValue, .pane(.shortcuts))

        case .inputDeviceUID: .string("", .pane(.microphone))
        case .recordingMaxMinutes: .int(0, .pane(.microphone))
        case .recordingCountInSeconds: .int(0, .pane(.microphone))
        case .autoMuteWhileRecording: .bool(false, .pane(.microphone))
        case .autoPauseMediaWhileRecording: .bool(false, .pane(.microphone))
        case .showRecordingStatusItem: .bool(true, .pane(.microphone))
        case .showRecordingPill: .bool(true, .pane(.microphone))

        case .liveCaptionsTranslate: .bool(false, .pane(.liveCaptions))
        case .liveCaptionsSource: .string("microphone", .pane(.liveCaptions))

        case .snippets: .owner(.pane(.snippets), survives: true)
        case .correctionRules: .owner(.pane(.corrections), survives: true)
        case .translate: .bool(false, .pane(.translation))
        case .translationSideBySide: .bool(true, .pane(.translation))

        case .readAloudVoices: .owner(.pane(.readAloud))
        case .readAloudRate: .double(1, .pane(.readAloud))
        case .showMostUsedPeople: .bool(true, .pane(.people))

        case .selectedModel: .owner(.pane(.transcriptionDefaults))
        case .selectedLanguageRaw: .string("", .pane(.transcriptionDefaults))
        case .expectedSpeakersRaw: .int(0, .pane(.transcriptionDefaults))
        case .pausePlayerOnAppHidden: .bool(false, .pane(.transcriptionDefaults))
        case .initialPrompt: .string("", .pane(.transcriptionDefaults))
        case .wordTimestamps: .bool(false, .pane(.transcriptionDefaults))
        case .diarize: .bool(false, .pane(.transcriptionDefaults))

        case .ignoredSegmentRules: .owner(.pane(.ignoredSegments))
        case .findReplaceRules: .owner(.pane(.findReplace), survives: true)

        case .exportPresets: .owner(.pane(.exportFormats), survives: true)
        case .subtitleCaptionLength: .string(CaptionLength.none.rawValue, .pane(.exportFormats))
        case .markdownTimestamps: .bool(false, .pane(.exportFormats))
        case .txtExportTimestamps: .bool(false, .pane(.exportFormats))
        case .htmlExportTheme: .string(HtmlExportTheme.light.rawValue, .pane(.exportFormats))

        case .batchExportPresets: .owner(.pane(.batchExport))
        case .batchExportFormats: .string("txt,srt", .pane(.batchExport))
        case .batchExportToSourceFolder: .bool(true, .pane(.batchExport))
        case .batchExportIncludeTimestamps: .bool(false, .pane(.batchExport))
        case .batchExportFormatOptions: .string("{}", .pane(.batchExport))

        case .autoExportRules: .owner(.pane(.autoExport), survives: true)
        case .autoExportFolder: .owner(.pane(.autoExport), survives: true)
        case .autoExportRecording: .bool(false, .pane(.autoExport))
        case .autoExportSummary: .bool(false, .pane(.autoExport))
        case .destinations: .owner(.pane(.sendTo), survives: true)

        case .aiServices: .owner(.pane(.aiServices), survives: true)
        case .languageModelSelection: .owner(.pane(.aiServices))
        case .remoteAIAcknowledged: .bool(false, .pane(.aiServices))
        case .userPrivacyMode: .bool(false, .pane(.aiServices))

        case .automationBridgeEnabled: .bool(Self.bridgeEnabledByDefault, .pane(.automation))
        case .sparkleChannel: .string(SparkleChannel.stable.rawValue, .pane(.updates))
        case .sparkleAutomatic: .bool(true, .pane(.updates))

        case .burnFontSize: .string(BurnFontSize.medium.rawValue, .noPane)
        case .burnTextColor: .string(BurnTextColor.white.rawValue, .noPane)
        case .burnOutline: .bool(true, .noPane)
        case .subtitleFPS: .double(30, .noPane)
        case .skipSilences: .bool(false, .noPane)
        case .playbackRate: .double(1, .noPane)
        case .showSubtitleQC: .bool(false, .noPane)
        case .transcriptCompact: .bool(false, .noPane)
        case .transcriptDisplayMode: .string(TranscriptDisplayMode.transcript.rawValue, .noPane)
        case .mainWindowAlwaysOnTop: .bool(false, .noPane)
        case .pinnedModel: .string("", .noPane)
        case .liveCaptionsFontSize: .double(22, .noPane)
        case .liveCaptionsOpacity: .double(1, .noPane)
        case .presenterFontSize: .double(96, .noPane)
        case .introductionComplete: .bool(false, .noPane)
        case .summaryOptions: .owner(.noPane)
        case .autostartSummary: .bool(false, .noPane)
        case .libraryGroupsByDate: .bool(true, .noPane)
        case .lastRecordSource: .string(AppModel.RecordSource.microphone.rawValue, .noPane)
        case .shortcutsSidebarCollapsed: .owner(.noPane)

        case .recordingPillOrigin: .owner(.dragSpot(resetBy: nil))
        case .dictationHUDSpots: .owner(.dragSpot(resetBy: .dictation))

        case .inspectorDetailsExpanded: .bool(false, .notBackedUp)
        case .inspectorInsightsExpanded: .bool(false, .notBackedUp)
        case .lastFindQuery: .string("", .notBackedUp)
        case .recentFiles: .string("[]", .notBackedUp)
        }
    }

    static var bridgeEnabledByDefault: Bool {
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
        case .pane, .noPane: true
        case .dragSpot, .notBackedUp: false
        }
    }.map(\.rawValue).sorted()

    /// The keys a pane's Reset leaves alone: the lists people make.
    static let paneResetSurvivors: Set<String> = Set(allCases.filter(\.descriptor.survivesPaneReset).map(\.rawValue))

    static func dragSpotKeys(resetBy pane: SettingsPaneScope) -> [String] {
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

    func set(_ value: Any?, for key: SettingKey) {
        set(value, forKey: key.rawValue)
    }

    func removeObject(for key: SettingKey) {
        removeObject(forKey: key.rawValue)
    }
}
