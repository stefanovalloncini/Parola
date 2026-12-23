import SwiftUI
import ParolaCore

enum SettingsPaneScope: String, CaseIterable, Identifiable {
    case general
    case customization
    case watchedFolders
    case recordMeetings
    case shortcuts
    case microphone
    case liveCaptions
    case dictation
    case snippets
    case words
    case translation
    case readAloud
    case people
    case transcriptionDefaults
    case ignoredSegments
    case exportFormats
    case batchExport
    case autoExport
    case sendTo
    case integrations
    case aiServices
    case prompts
    case automation
    case updates
    case advanced

    var id: String { rawValue }

    var label: String {
        switch self {
        case .general: return "General"
        case .customization: return "Appearance"
        case .watchedFolders: return "Watched Folders"
        case .recordMeetings: return "Meetings"
        case .shortcuts: return "Shortcuts"
        case .microphone: return "Microphone"
        case .liveCaptions: return "Live Captions"
        case .dictation: return "Dictation"
        case .snippets: return "Snippets"
        case .words: return "Words"
        case .translation: return "Translation"
        case .readAloud: return "Read Aloud"
        case .people: return "People"
        case .transcriptionDefaults: return "Transcription Defaults"
        case .ignoredSegments: return "Ignored Phrases"
        case .exportFormats: return "Export Presets"
        case .batchExport: return "Batch Export"
        case .autoExport: return "Auto-Export"
        case .sendTo: return "Send To"
        case .integrations: return "Links"
        case .aiServices: return "AI Services"
        case .prompts: return "Prompts"
        case .automation: return "MCP & Automation"
        case .updates: return "Updates"
        case .advanced: return "Advanced"
        }
    }

    var localizedLabel: String {
        switch self {
        case .general: return String(localized: "General")
        case .customization: return String(localized: "Appearance")
        case .watchedFolders: return String(localized: "Watched Folders")
        case .recordMeetings: return String(localized: "Meetings")
        case .shortcuts: return String(localized: "Shortcuts")
        case .microphone: return String(localized: "Microphone")
        case .liveCaptions: return String(localized: "Live Captions")
        case .dictation: return String(localized: "Dictation")
        case .snippets: return String(localized: "Snippets")
        case .words: return String(localized: "Words")
        case .translation: return String(localized: "Translation")
        case .readAloud: return String(localized: "Settings.Route.ReadAloud")
        case .people: return String(localized: "People")
        case .transcriptionDefaults: return String(localized: "Transcription Defaults")
        case .ignoredSegments: return String(localized: "Ignored Phrases")
        case .exportFormats: return String(localized: "Export Presets")
        case .batchExport: return String(localized: "Batch Export")
        case .autoExport: return String(localized: "Auto-Export")
        case .sendTo: return String(localized: "Send To")
        case .integrations: return String(localized: "Links")
        case .aiServices: return String(localized: "AI Services")
        case .prompts: return String(localized: "Prompts")
        case .automation: return String(localized: "MCP & Automation")
        case .updates: return String(localized: "Updates")
        case .advanced: return String(localized: "Advanced")
        }
    }

    /// Search keywords surfaced by the sidebar search beyond the label match.
    var searchKeywords: [String] {
        switch self {
        case .general: return ["karaoke", "highlight", "streaming", "instructions", "prompt", "menu bar", "dock", "hide", "sound", "duplicate", "already transcribed", "login", "launch", "startup", "title", "window", "new window", "notification", "notify", "notifica", "avviso", "delete audio", "keep audio", "retention", "transcript only", "disk space", "elimina audio", "solo trascrizione", "widget", "desktop", "scrivania"]
        case .customization: return ["customization", "personalizzazione", "appearance", "theme", "light", "dark", "monospaced", "accent", "color", "slate", "terracotta", "sea", "sage", "indigo", "custom colors", "palette"]
        case .watchedFolders: return ["watch", "folder", "auto", "drop"]
        case .recordMeetings: return ["record meetings", "registra riunioni", "zoom", "teams", "meet", "webex", "slack", "meeting", "call", "browser", "detect", "auto-record", "auto-stop", "automatically", "finish", "system audio", "permission", "screen recording", "consent", "microphone", "my voice", "calendar", "event", "calendario", "evento"]
        case .shortcuts: return ["hotkey", "shortcut", "key combo", "mic recording", "dictation key", "translate", "traduci", "global", "keyboard", "accessibility", "buttons", "tiles", "sidebar", "library page", "record zoom", "scorciatoie", "pulsanti", "barra laterale", "live captions", "scratchpad", "sottotitoli"]
        case .microphone: return ["mic", "input device", "vu", "level", "preview", "count-in", "mute", "pause media", "music", "spotify", "auto-stop", "when a recording stops", "transcribe later", "audio only", "save audio", "trascrivi dopo", "solo audio"] + Self.recordingControlsKeywords
        case .liveCaptions: return ["captions", "translate", "live", "appearance", "style", "size", "opacity", "cinema", "aspetto", "stile", "dimensione", "opacità"]
        case .dictation: return ["model", "hotkey", "f5", "push to talk", "toggle", "indicator", "notch", "overlay", "cleanup", "style", "fits the app", "workflows", "per-app", "hud", "opacity", "context", "clipboard", "screen", "ocr", "paste delay", "self-corrections", "url rule", "keyboard language", "language", "sound", "sounds", "chime", "history", "recent dictations", "keep for", "audio"]
        case .snippets: return ["snippet", "expand", "abbreviation", "trigger", "placeholder", "date", "time"]
        case .words: return ["correction", "corrections", "fix", "replace", "find & replace", "find and replace", "regex", "term pack", "substitution", "rule", "dictation", "vocabulary", "learned", "starred", "correzioni", "trova e sostituisci", "parole"]
        case .translation: return ["translate", "english", "side by side", "language"]
        case .readAloud: return ["voice", "speak", "speech", "text to speech", "tts", "listen", "read aloud", "premium", "enhanced", "voce", "leggi", "lettura ad alta voce", "sintesi vocale", "voices", "voci", "supertonic", "pocket", "personal voice", "voce personale", "download"]
        case .people: return ["people", "person", "speaker", "diarize", "identify speakers", "name", "colour", "color", "merge"]
        case .transcriptionDefaults: return ["default", "model", "language", "engine", "whisper", "vocabulary", "jargon", "names", "speakers", "detect speakers", "diarize", "word timestamps", "hesitations", "um", "uh", "filler", "apple speech", "playback"]
        case .ignoredSegments: return ["ignored segments", "segmenti ignorati", "filler", "uh", "um", "ignore", "skip", "music", "subscribe", "suggested", "hallucination", "thanks for watching", "applause", "musica", "iscriviti", "suggerite", "frasi", "allucinazioni", "riempitivi"]
        case .exportFormats: return ["preset", "format", "export formats", "txt", "srt", "vtt", "csv", "tsv", "docx", "pdf", "markdown", "html", "json", "jsonl", "fcpxml", "final cut", "lrc", "lyrics", "dote", "avid", "timecode", "subtitles", "line length", "qc", "timestamps", "html theme", "hide personal data", "privacy", "redact", "anonymize", "dati personali", "nascondi"]
        case .batchExport: return ["batch", "multiple files", "drag drop", "queue", "folder", "preset"]
        case .autoExport: return ["auto export", "rule", "preset", "folder", "parola document"]
        case .sendTo: return ["obsidian", "vault", "send", "destination", "note", "markdown", "frontmatter", "wikilink", "webhook", "zapier", "make", "n8n", "notion", "bear", "apple notes", "notes", "rest", "api", "json"]
        case .integrations: return ["yt-dlp", "deno", "tools", "set up", "update", "remove", "youtube", "homebrew", "install", "link", "video", "integrations", "strumenti", "configura", "aggiorna", "rimuovi"]
        case .aiServices: return ["openai", "anthropic", "claude", "groq", "cerebras", "ollama", "local model", "api key", "endpoint", "llm", "summary", "chat", "cleanup", "apple intelligence", "privacy", "cloud", "on this mac", "online", "hide personal data", "dati personali"]
        case .prompts: return ["prompt", "cleanup", "translate", "bullet", "action", "trigger words", "assistant", "rewrite"]
        case .automation: return ["mcp", "bridge", "claude code", "codex", "cursor", "connect", "loopback", "terminal", "command line", "save transcripts", "libreria", "terminale"]
        case .updates: return ["sparkle", "appcast", "auto-update", "install"]
        case .advanced: return ["reset", "backup", "restore", "export settings", "import settings", "diagnostics", "logs"]
        }
    }

    /// The take's menu bar and pill switches and its marker labels, which the Microphone pane shows, and Record Meetings in a build without that pane.
    static let recordingControlsKeys = [SettingKey.showRecordingStatusItem, .showRecordingPill, .markerLabels].map(\.rawValue)
    static let recordingControlsKeywords = ["menu bar", "pill", "floating", "marker", "label", "barra dei menu", "pillola", "fluttuante", "marcatore", "etichetta"]

    /// What a pane holds only in some builds: Record Meetings shows the recording switches where there is no Microphone pane, so its reset and its search cover them there.
    func defaultsKeys(features: FeatureSet) -> [String] {
        guard self == .recordMeetings, RecordMeetingsPane.showsRecordingControls(features: features) else { return defaultsKeys }
        return defaultsKeys + Self.recordingControlsKeys
    }

    /// What the pane's Reset to Defaults clears: its settings and where its panel was dragged, never the lists people made. Ignored Segments' list is not one of them: clearing it restores the suggested phrases.
    func resetKeys(features: FeatureSet) -> [String] {
        defaultsKeys(features: features).filter { !SettingKey.paneResetSurvivors.contains($0) } + SettingKey.dragSpots(resetBy: self)
    }

    func sharesKeysWithAnotherPane(features: FeatureSet) -> Bool {
        let mine = Set(resetKeys(features: features))
        return SettingsPaneScope.allCases.contains { $0 != self && !mine.isDisjoint(with: $0.defaultsKeys(features: features)) }
    }

    func searchKeywords(features: FeatureSet) -> [String] {
        guard self == .recordMeetings, RecordMeetingsPane.showsRecordingControls(features: features) else { return searchKeywords }
        return searchKeywords + Self.recordingControlsKeywords
    }

    /// What the pane shows. parola.modelsStoragePath is in no pane's list: it points at a machine-specific folder.
    var defaultsKeys: [String] {
        SettingKey.keysByPane[self] ?? []
    }
}

/// Persisted settings that no Settings pane hosts — they are set from the transcript view, the Library page,
/// the burn-in sheet and the captions windows. They stay out of `SettingsPaneScope.defaultsKeys` so a
/// pane's own Reset button only clears what that pane shows, but a backup or a full reset covers them.
enum UnscopedSettingsKeys {
    static let all: [String] = SettingKey.noPaneKeys

    /// Where the recording pill and the dictation HUD were dragged: a full reset clears them, a backup leaves them out since they name this Mac's screens.
    static let dragSpots: [String] = SettingKey.dragSpotKeys
}

struct ResetPaneButton: View {
    let scope: SettingsPaneScope
    @Environment(AppModel.self) private var model
    @State private var confirming = false

    /// Beside other panes behind one row of the sidebar, the button says which of them it resets.
    private var isPartOfAPage: Bool {
        guard let route = SettingsRoute(rawValue: scope.rawValue) else { return false }
        return SettingsSidebarCatalog.page(of: route, features: model.features).parts.count > 1
    }

    var body: some View {
        if scope.resetKeys(features: model.features).isEmpty {
            EmptyView()
        } else {
            Section {
            } footer: {
                HStack {
                    Spacer()
                    Button {
                        confirming = true
                    } label: {
                        if isPartOfAPage { Text("Reset \(scope.localizedLabel) to Defaults") } else { Text("Reset to Defaults") }
                    }
                    .axLeaf("Pane.Button.ResetToDefaults.\(scope.rawValue)")
                    .confirmationDialog(
                        String(localized: "Reset \(scope.localizedLabel) to defaults?"),
                        isPresented: $confirming,
                        titleVisibility: .visible
                    ) {
                        Button("Reset", role: .destructive) {
                            SettingsResetService.reset(scope: scope, features: model.features)
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        if scope == .ignoredSegments {
                            Text("Replaces your phrases with the suggested ones.")
                        } else if scope == .exportFormats, model.settings.hidesPersonalData, !PersonalDataHider(model).isManaged {
                            Text("Clears the saved settings on this pane. Personal data is no longer hidden.")
                        } else if scope.sharesKeysWithAnotherPane(features: model.features) {
                            Text("Clears the saved settings on this pane, including any of them shown on another pane too.")
                        } else {
                            Text("Clears the saved settings on this pane.")
                        }
                    }
                }
            }
        }
    }
}

enum SettingsResetService {
    @MainActor
    static func reset(scope: SettingsPaneScope, features: FeatureSet = .all) {
        let defaults = DefaultsStore.current
        for key in scope.resetKeys(features: features) {
            defaults.removeObject(forKey: key)
        }
        NotificationCenter.default.post(name: .parolaSettingsReset, object: scope)
    }

    @MainActor
    static func resetAll() {
        let defaults = DefaultsStore.current
        for scope in SettingsPaneScope.allCases {
            for key in scope.defaultsKeys {
                defaults.removeObject(forKey: key)
            }
        }
        for key in UnscopedSettingsKeys.all + UnscopedSettingsKeys.dragSpots {
            defaults.removeObject(forKey: key)
        }
        NotificationCenter.default.post(name: .parolaSettingsReset, object: nil)
    }
}

extension Notification.Name {
    static let parolaSettingsReset = Notification.Name("ParolaSettingsResetNotification")
}

