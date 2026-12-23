import AppKit
import SwiftUI
import ParolaCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingKey.settingsParts.rawValue, store: DefaultsStore.current) private var lastParts = SettingKey.settingsParts.defaultString
    @State private var search: String = ""

    private var route: Binding<SettingsRoute> {
        Binding(
            get: {
                let stored = SettingsRoute(resolving: model.settingsPane) ?? .general
                return stored.isVisible(features: model.features) ? stored : .general
            },
            set: {
                // In the same update as the switch: the editor's onDisappear would repaint after the next pane appeared.
                model.commitPaletteDraft()
                model.settingsPane = $0.rawValue
            }
        )
    }

    private var selection: Binding<SettingsRoute?> {
        Binding(
            get: { route.wrappedValue },
            set: { if let picked = $0 { route.wrappedValue = picked } }
        )
    }

    var body: some View {
        let current = route.wrappedValue
        NavigationSplitView {
            SettingsSidebar(selection: selection, search: search, features: model.features, lastParts: SettingsParts(stored: lastParts))
                .navigationSplitViewColumnWidth(min: 200, ideal: 234, max: 280)
        } detail: {
            SettingsDetail(page: SettingsSidebarCatalog.page(of: current, features: model.features), route: route)
                .environment(\.opensSettingsFolds, !search.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .searchable(text: $search, placement: .sidebar, prompt: Text("Search Settings…"))
        .frame(minWidth: 880, idealWidth: 900, maxWidth: .infinity,
               minHeight: 600, idealHeight: 640, maxHeight: .infinity)
        .onChange(of: current, initial: true) { _, shown in
            var parts = SettingsParts(stored: lastParts)
            if parts.note(shown, on: SettingsSidebarCatalog.page(of: shown, features: model.features)) { lastParts = parts.stored }
        }
        .axBranch("Settings")
    }
}

// MARK: - Routes

enum SettingsRoute: String, CaseIterable, Identifiable, Hashable {
    case general, customization, watchedFolders, recordMeetings, shortcuts
    case microphone, liveCaptions, dictation, snippets, words
    case localModels, transcriptionDefaults, translation, readAloud, people, ignoredSegments
    case exportFormats, batchExport, autoExport, sendTo, integrations
    case aiServices, prompts
    case automation
    case updates
    case advanced

    var id: String { rawValue }

    /// A pane by its stored or linked name; the two lists the word list replaced open it.
    init?(resolving name: String) {
        switch name {
        case "corrections", "findReplace": self = .words
        default: self.init(rawValue: name)
        }
    }

    private var meta: SettingsRouteMeta { SettingsRouteMeta.table[self]! }

    var titleKey: String { meta.titleKey }
    var label: String { String(localized: String.LocalizationValue(meta.titleKey)) }
    var localizedLabelKey: LocalizedStringKey { LocalizedStringKey(meta.titleKey) }
    var summary: String { String(localized: String.LocalizationValue(meta.summaryKey)) }
    var symbol: String { meta.symbol }
    var paneScope: SettingsPaneScope? { meta.scope }

    func isVisible(features: FeatureSet) -> Bool {
        switch self {
        case .dictation, .snippets:
            return features.isEnabled(.dictation)
        case .recordMeetings: return features.isEnabled(.meetings)
        case .liveCaptions: return features.isEnabled(.liveCaptions)
        case .batchExport: return features.isEnabled(.batch)
        case .prompts, .aiServices: return features.isEnabled(.ai)
        case .automation: return features.isEnabled(.automation)
        case .watchedFolders: return features.isEnabled(.watchedFolders)
        case .sendTo: return features.isEnabled(.destinations)
        case .microphone:
            return features.isEnabled(.micRecording) || features.isEnabled(.dictation)
                || features.isEnabled(.liveCaptions)
        // The pane only hosts the yt-dlp installer today.
        case .integrations: return features.isEnabled(.youtube)
        default: return true
        }
    }

    /// Search terms for routes without a pane scope; scoped routes get theirs from the scope.
    var extraSearchKeywords: [String] {
        switch self {
        case .localModels: return ["model", "whisper", "parakeet", "apple speech", "download", "storage", "delete", "activate", "default", "models folder", "model storage", "cache", "reveal"]
        default: return []
        }
    }

    var searchTerms: [String] {
        var terms = [label.lowercased(), summary.lowercased()]
        terms.append(contentsOf: extraSearchKeywords.map { $0.lowercased() })
        if let paneScope {
            terms.append(contentsOf: paneScope.searchKeywords.map { $0.lowercased() })
        }
        return terms
    }
}

private struct SettingsRouteMeta {
    let titleKey: String
    let summaryKey: String
    let symbol: String
    let scope: SettingsPaneScope?

    static let table: [SettingsRoute: SettingsRouteMeta] = [
        .general: SettingsRouteMeta(titleKey: "General", summaryKey: "How Parola starts, and what goes for every transcript.", symbol: "gearshape", scope: .general),
        .customization: SettingsRouteMeta(titleKey: "Appearance", summaryKey: "Light or dark, the colors, and how a transcript looks.", symbol: "paintpalette", scope: .customization),
        .watchedFolders: SettingsRouteMeta(titleKey: "Watched Folders", summaryKey: "Put a recording in one of these folders and Parola transcribes it.", symbol: "folder.badge.gearshape", scope: .watchedFolders),
        .recordMeetings: SettingsRouteMeta(titleKey: "Meetings", summaryKey: "Recording calls, and what Parola does when one starts.", symbol: DS.categorySymbol(for: .meeting), scope: .recordMeetings),
        .shortcuts: SettingsRouteMeta(titleKey: "Shortcuts", summaryKey: "Keys that work in any app, and the buttons in Parola's window.", symbol: DS.Symbol.keyboardShortcuts, scope: .shortcuts),
        .microphone: SettingsRouteMeta(titleKey: "Microphone", summaryKey: "Which microphone Parola uses, and what happens while it records.", symbol: DS.Symbol.microphone, scope: .microphone),
        .liveCaptions: SettingsRouteMeta(titleKey: "Live Captions", summaryKey: "Captions of what you say or what your Mac plays, in a floating window.", symbol: "captions.bubble", scope: .liveCaptions),
        .dictation: SettingsRouteMeta(titleKey: "Dictation", summaryKey: "Speak, and Parola types it in the app you're using.", symbol: DS.categorySymbol(for: .dictation), scope: .dictation),
        .snippets: SettingsRouteMeta(titleKey: "Snippets", summaryKey: "Say a few words while you dictate, and Parola writes a longer text.", symbol: "text.append", scope: .snippets),
        .words: SettingsRouteMeta(titleKey: "Words", summaryKey: "Names and terms Parola gets wrong, and how to write them.", symbol: "text.badge.checkmark", scope: .words),
        .localModels: SettingsRouteMeta(titleKey: "Local Models", summaryKey: "Speech models on this Mac, and the space they take up.", symbol: DS.Symbol.speechModel, scope: nil),
        .transcriptionDefaults: SettingsRouteMeta(titleKey: "Transcription Defaults", summaryKey: "The model, the language and the cleanup for new transcripts.", symbol: DS.categorySymbol(for: .transcription), scope: .transcriptionDefaults),
        .translation: SettingsRouteMeta(titleKey: "Translation", summaryKey: "How Parola translates a transcript, and how it shows the result.", symbol: DS.Symbol.translation, scope: .translation),
        .readAloud: SettingsRouteMeta(titleKey: "Settings.Route.ReadAloud", summaryKey: "The voice Parola reads with, one for each language.", symbol: DS.Symbol.readAloud, scope: .readAloud),
        .people: SettingsRouteMeta(titleKey: "People", summaryKey: "The people you name in transcripts, their colors and their voices.", symbol: DS.Symbol.people, scope: .people),
        .ignoredSegments: SettingsRouteMeta(titleKey: "Ignored Phrases", summaryKey: "Phrases Parola leaves out when they are all that a line says.", symbol: "line.3.horizontal.decrease", scope: .ignoredSegments),
        .exportFormats: SettingsRouteMeta(titleKey: "Export Presets", summaryKey: "The files Parola can write, each under a name you choose.", symbol: DS.Symbol.export, scope: .exportFormats),
        .batchExport: SettingsRouteMeta(titleKey: "Batch Export", summaryKey: "The files Parola writes when you transcribe several at once.", symbol: DS.Symbol.queue, scope: .batchExport),
        .autoExport: SettingsRouteMeta(titleKey: "Auto-Export", summaryKey: "Saves a transcript as a file as soon as it's ready.", symbol: "doc.badge.gearshape", scope: .autoExport),
        .sendTo: SettingsRouteMeta(titleKey: "Send To", summaryKey: "Sends a transcript to Apple Notes, Notion, Obsidian and others.", symbol: "paperplane", scope: .sendTo),
        .integrations: SettingsRouteMeta(titleKey: "Links", summaryKey: "What Parola needs to transcribe a video or another link.", symbol: "link", scope: .integrations),
        .aiServices: SettingsRouteMeta(titleKey: "AI Services", summaryKey: "Which AI writes your summaries, answers and translations.", symbol: "sparkles", scope: .aiServices),
        .prompts: SettingsRouteMeta(titleKey: "Prompts", summaryKey: "What you can ask the AI to do with a text, and your own requests.", symbol: "text.book.closed", scope: .prompts),
        .automation: SettingsRouteMeta(titleKey: "MCP & Automation", summaryKey: "For people who want Claude Code, Codex or a script to use Parola.", symbol: "bolt", scope: .automation),
        .updates: SettingsRouteMeta(titleKey: "Updates", summaryKey: "New versions of Parola, and when to install them.", symbol: DS.Symbol.update, scope: .updates),
        .advanced: SettingsRouteMeta(titleKey: "Advanced", summaryKey: "Save, restore or reset your settings, and get a log when something goes wrong.", symbol: "wrench.and.screwdriver", scope: .advanced)
    ]
}

/// One row of the sidebar: a pane, or panes that belong together, each a part of the page behind the control at its top.
struct SettingsPage: Identifiable, Equatable {
    /// The first part's name, also in a build without that part.
    let id: String
    let titleKey: String?
    let parts: [SettingsRoute]

    init(_ titleKey: String? = nil, _ parts: SettingsRoute...) {
        self.init(id: parts[0].rawValue, titleKey: titleKey, parts: parts)
    }

    private init(id: String, titleKey: String?, parts: [SettingsRoute]) {
        self.id = id
        self.titleKey = titleKey
        self.parts = parts
    }

    /// With one part left the page is that pane, under its own name.
    var label: String {
        guard parts.count > 1, let titleKey else { return parts.first?.label ?? "" }
        return String(localized: String.LocalizationValue(titleKey))
    }

    var symbol: String { parts.first?.symbol ?? "" }

    func keeping(_ isKept: (SettingsRoute) -> Bool) -> SettingsPage? {
        let kept = parts.filter(isKept)
        return kept.isEmpty ? nil : SettingsPage(id: id, titleKey: titleKey, parts: kept)
    }
}

/// The part each page showed last, which its row in the sidebar opens again.
struct SettingsParts {
    private var byPage: [String: String]

    init(stored: String) {
        byPage = (try? JSONDecoder().decode([String: String].self, from: Data(stored.utf8))) ?? [:]
    }

    var stored: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(byPage)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    func part(of page: SettingsPage) -> SettingsRoute? {
        page.parts.first { $0.rawValue == byPage[page.id] } ?? page.parts.first
    }

    /// True when that was news.
    mutating func note(_ route: SettingsRoute, on page: SettingsPage) -> Bool {
        guard page.parts.count > 1, part(of: page) != route else { return false }
        byPage[page.id] = route.rawValue
        return true
    }
}

struct SidebarGroup: Identifiable {
    let id: String
    let titleKey: String
    let pages: [SettingsPage]

    var title: LocalizedStringKey { LocalizedStringKey(titleKey) }
    var routes: [SettingsRoute] { pages.flatMap(\.parts) }
}

enum SettingsSidebarCatalog {
    private static let words = SettingsPage("Words and Snippets", .words, .snippets)

    static let all: [SidebarGroup] = [
        SidebarGroup(id: "start", titleKey: "Settings.Group.App", pages: [
            SettingsPage("General", .general, .updates, .advanced), SettingsPage(nil, .customization), SettingsPage(nil, .shortcuts),
        ]),
        SidebarGroup(id: "capture", titleKey: "Settings.Group.Capture", pages: [
            SettingsPage(nil, .microphone), SettingsPage(nil, .recordMeetings), SettingsPage(nil, .liveCaptions),
        ]),
        SidebarGroup(id: "dictation", titleKey: "Settings.Group.Dictation", pages: [SettingsPage(nil, .dictation), words]),
        SidebarGroup(id: "transcription", titleKey: "Settings.Group.Transcripts", pages: [
            SettingsPage(nil, .localModels), SettingsPage("Settings.Page.Transcription", .transcriptionDefaults, .ignoredSegments),
            SettingsPage("Files and Links", .watchedFolders, .integrations), SettingsPage(nil, .people), SettingsPage(nil, .translation),
            SettingsPage(nil, .readAloud),
        ]),
        SidebarGroup(id: "sharing", titleKey: "Settings.Group.Sharing", pages: [
            SettingsPage("Settings.Page.Export", .exportFormats, .batchExport, .autoExport), SettingsPage(nil, .sendTo),
            SettingsPage("Settings.Page.AI", .aiServices, .prompts), SettingsPage(nil, .automation),
        ]),
    ]

    /// Words also changes transcripts, so it stays reachable without dictation, under Transcripts.
    static func groups(features: FeatureSet) -> [SidebarGroup] {
        guard !features.isEnabled(.dictation) else { return all }
        return all.map { group in
            switch group.id {
            case "dictation": SidebarGroup(id: group.id, titleKey: group.titleKey, pages: group.pages.filter { $0 != words })
            case "transcription": SidebarGroup(id: group.id, titleKey: group.titleKey, pages: group.pages + [words])
            default: group
            }
        }
    }

    /// The page a pane is part of, without the parts this build has no feature for.
    static func page(of route: SettingsRoute, features: FeatureSet) -> SettingsPage {
        all.lazy.flatMap(\.pages).first { $0.parts.contains(route) }?.keeping { $0 == route || $0.isVisible(features: features) }
            ?? SettingsPage(nil, route)
    }

    /// Where a pane is, as a text names it: its page, then the part of it.
    static func path(of route: SettingsRoute, features: FeatureSet) -> String {
        let page = page(of: route, features: features).label
        return page == route.label ? page : "\(page) ▸ \(route.label)"
    }

    static func visibleGroups(features: FeatureSet, search: String) -> [SidebarGroup] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        return groups(features: features).compactMap { group in
            let pages = group.pages.compactMap { page -> SettingsPage? in
                let shown = page.keeping { $0.isVisible(features: features) }
                guard let shown, !query.isEmpty else { return shown }
                // The name the parts share counts once no part answers the search itself.
                return shown.keeping { matches(route: $0, query: query, features: features) }
                    ?? (shown.label.lowercased().contains(query) ? shown : nil)
            }
            return pages.isEmpty ? nil : SidebarGroup(id: group.id, titleKey: group.titleKey, pages: pages)
        }
    }

    static func matches(route: SettingsRoute, query: String, features: FeatureSet = .all) -> Bool {
        if searchTerms[route]?.contains(where: { $0.contains(query) }) ?? false { return true }
        let buildTerms = route.paneScope?.searchKeywords(features: features) ?? []
        return buildTerms.contains { $0.lowercased().contains(query) }
    }

    /// Lowercased once per launch — a macOS app can't change its language without relaunching.
    private static let searchTerms: [SettingsRoute: [String]] = Dictionary(
        uniqueKeysWithValues: SettingsRoute.allCases.map { ($0, $0.searchTerms) }
    )
}

// MARK: - Sidebar

private struct SettingsSidebar: View {
    @Binding var selection: SettingsRoute?
    let search: String
    let features: FeatureSet
    let lastParts: SettingsParts

    private var isSearching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        List(selection: $selection) {
            ForEach(SettingsSidebarCatalog.visibleGroups(features: features, search: search)) { group in
                Section(group.title) {
                    // A search word leads to the part that has it, by the part's own name.
                    ForEach(isSearching ? group.routes.map { SettingsPage(nil, $0) } : group.pages) { page in
                        row(page, in: group)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func row(_ page: SettingsPage, in group: SidebarGroup) -> some View {
        Label {
            Text(verbatim: page.label)
        } icon: {
            SettingsIconTile(symbol: page.symbol, color: DS.settingsGroupTint(for: group.id))
        }
        .tag(page.parts.first { $0 == selection } ?? lastParts.part(of: page) ?? .general)
        .axLeaf("Sidebar.Button.\(page.id)")
    }
}

/// System Settings' sidebar tile: a filled glyph in white on a rounded square of one system colour.
struct SettingsIconTile: View {
    let symbol: String
    let color: Color
    var side: CGFloat = 20

    var body: some View {
        Image(systemName: symbol)
            .symbolVariant(.fill)
            .font(.system(size: Self.glyphSize(symbol, side: side), weight: .medium))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: side * 0.25, style: .continuous))
            .accessibilityHidden(true)
    }

    /// The box a glyph keeps inside the tile, leaving a margin to the edge as System Settings does.
    nonisolated static func glyphBox(side: CGFloat) -> CGSize {
        CGSize(width: side * 0.7, height: side * 0.7)
    }

    /// A glyph that fits the box at `side * 0.55` keeps that size; a wide or badged one is drawn smaller until it fits.
    static func glyphSize(_ symbol: String, side: CGFloat) -> CGFloat {
        let key = "\(symbol)@\(side)"
        if let fitted = fittedSizes[key] { return fitted }
        let size = side * 0.55
        let box = glyphBox(side: side)
        let drawn = drawnSize(symbol, pointSize: size)
        let scale = drawn.width > 0 && drawn.height > 0 ? min(1, box.width / drawn.width, box.height / drawn.height) : 1
        fittedSizes[key] = size * scale
        return size * scale
    }

    /// The glyph as `.symbolVariant(.fill)` draws it: the filled form where the symbol has one.
    static func drawnSize(_ symbol: String, pointSize: CGFloat) -> CGSize {
        let filled = NSImage(systemSymbolName: symbol + ".fill", accessibilityDescription: nil)
        let image = filled ?? NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return image?.withSymbolConfiguration(.init(pointSize: pointSize, weight: .medium))?.size ?? .zero
    }

    private static var fittedSizes: [String: CGFloat] = [:]
}

// MARK: - Detail

private struct SettingsDetail: View {
    let page: SettingsPage
    @Binding var route: SettingsRoute
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if page.parts.count > 1 { partPicker }
            route.pane
                .frame(maxHeight: .infinity)
        }
        .navigationTitle(page.label)
        .navigationSubtitle(route.summary)
        .id(model.themeRevision)
    }

    private var partPicker: some View {
        Picker(selection: $route) {
            ForEach(page.parts) { part in
                Text(part.localizedLabelKey).tag(part)
            }
        } label: {
            Text(verbatim: page.label)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .frame(maxWidth: .infinity)
        .padding(.top, DS.Spacing.regular)
        .axLeaf("Picker.Part")
    }
}

extension SettingsRoute {
    @MainActor @ViewBuilder
    var pane: some View {
        switch self {
        case .general: GeneralPane()
        case .customization: CustomizationPane()
        case .watchedFolders: WatchedFoldersPane()
        case .recordMeetings: RecordMeetingsPane()
        case .shortcuts: ShortcutsPane()
        case .microphone: MicrophonePane()
        case .liveCaptions: LiveCaptionsPane()
        case .dictation: DictationPane()
        case .snippets: SnippetsPane()
        case .words: WordsPane()
        case .localModels: ModelsSettingsPane()
        case .transcriptionDefaults: TranscriptionDefaultsPane()
        case .translation: TranslationPane()
        case .readAloud: ReadAloudPane()
        case .people: PeoplePane()
        case .ignoredSegments: IgnoredSegmentsPane()
        case .exportFormats: ExportFormatsPane()
        case .batchExport: BatchExportSettingsPane()
        case .autoExport: AutoExportPane()
        case .sendTo: SendToPane()
        case .integrations: IntegrationsPane()
        case .aiServices: AIServicesPane()
        case .prompts: PromptsPane()
        case .automation: AutomationPane()
        case .updates: UpdatesPane()
        case .advanced: AdvancedPane()
        }
    }
}

// MARK: - Section & row primitives

/// A pane's page: one grouped form, so its sections and rows take the system's type, spacing and row height.
struct SettingsForm<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        Form {
            content
        }
        .formStyle(.grouped)
    }
}

struct SettingsSection<Content: View>: View {
    let title: LocalizedStringKey?
    @ViewBuilder var content: Content

    init(_ title: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        Section {
            content
        } header: {
            if let title {
                Text(title)
            }
        }
    }
}

struct SettingRow<Trailing: View>: View {
    private let titleText: Text
    private let descriptionText: Text?
    @ViewBuilder var trailing: Trailing

    init(_ title: LocalizedStringKey, description: LocalizedStringKey? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.titleText = Text(title)
        self.descriptionText = description.map { Text($0) }
        self.trailing = trailing()
    }

    init(_ title: LocalizedStringKey, descriptionVerbatim: String?, @ViewBuilder trailing: () -> Trailing) {
        self.titleText = Text(title)
        self.descriptionText = descriptionVerbatim.map { Text($0) }
        self.trailing = trailing()
    }

    init(titleVerbatim: String, description: LocalizedStringKey? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.titleText = Text(titleVerbatim)
        self.descriptionText = description.map { Text($0) }
        self.trailing = trailing()
    }

    init(titleVerbatim: String, descriptionVerbatim: String?, @ViewBuilder trailing: () -> Trailing) {
        self.titleText = Text(titleVerbatim)
        self.descriptionText = descriptionVerbatim.map { Text($0) }
        self.trailing = trailing()
    }

    var body: some View {
        LabeledContent {
            trailing
                .toggleStyle(.switch)
        } label: {
            titleText
            if let descriptionText {
                descriptionText
            }
        }
    }
}

/// A setting that is one switch. The switch carries the row's words itself: `.labelsHidden()` takes its press away from VoiceOver.
struct SettingToggle: View {
    private let titleText: Text
    private let descriptionText: Text?
    @Binding private var isOn: Bool

    init(_ title: LocalizedStringKey, description: LocalizedStringKey? = nil, isOn: Binding<Bool>) {
        self.titleText = Text(title)
        self.descriptionText = description.map { Text($0) }
        self._isOn = isOn
    }

    init(_ title: LocalizedStringKey, descriptionVerbatim: String?, isOn: Binding<Bool>) {
        self.titleText = Text(title)
        self.descriptionText = descriptionVerbatim.map { Text($0) }
        self._isOn = isOn
    }

    init(titleVerbatim: String, isOn: Binding<Bool>) {
        self.titleText = Text(titleVerbatim)
        self.descriptionText = nil
        self._isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            titleText
            if let descriptionText {
                descriptionText
            }
        }
        .toggleStyle(.switch)
    }
}

/// A switch beside other controls, its name only spoken. A hidden label takes the switch's press away from VoiceOver, so it gets one here.
struct SettingSwitch: View {
    private let title: LocalizedStringKey
    @Binding private var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: LocalizedStringKey, isOn: Binding<Bool>) {
        self.title = title
        self._isOn = isOn
    }

    var body: some View {
        Toggle("", isOn: $isOn)
            .toggleStyle(.switch)
            .labelsHidden()
            .accessibilityLabel(Text(title))
            .accessibilityAction { if isEnabled { isOn.toggle() } }
    }
}

enum FormRowMetrics {
    /// What a grouped form leaves above and under a row's content.
    static let margin: CGFloat = 10
}

/// A setting with the ones that belong to it indented under it. They are one row of the form, whose own separators run full width
/// whatever a row asks for.
struct SettingRowGroup<Parent: View, Children: View>: View {
    @ViewBuilder var parent: Parent
    @ViewBuilder var children: Children

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            parent
            Group(subviews: children) { rows in
                ForEach(rows) { row in
                    Divider()
                        .padding(.vertical, FormRowMetrics.margin)
                    row
                }
            }
            .padding(.leading, 20)
        }
    }
}

extension EnvironmentValues {
    /// On while the sidebar's search has text, so a search word never leads to a setting behind a closed fold.
    @Entry var opensSettingsFolds = false
}

/// Settings few people need, closed at the end of a section or a pane. Open, each is a row of the form like any other.
struct SettingsFold<Content: View>: View {
    private let title: LocalizedStringKey
    private let leaf: String
    private let content: Content

    @State private var isOpen: Bool
    @Environment(\.opensSettingsFolds) private var opensAll

    /// `startsOpen` for a fold that already holds something the person set.
    init(_ title: LocalizedStringKey, leaf: String, startsOpen: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.leaf = leaf
        self.content = content()
        _isOpen = State(initialValue: startsOpen)
    }

    var body: some View {
        let shows = isOpen || opensAll
        Button { isOpen.toggle() } label: {
            HStack(spacing: DS.Spacing.snug) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(DS.Color.secondaryText)
                    .rotationEffect(.degrees(shows ? 90 : 0))
                    .accessibilityHidden(true)
                Text(title)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(.quiet)
        .accessibilityValue(shows ? Text("Expanded") : Text("Collapsed"))
        .axLeaf(leaf)
        if shows { content }
    }
}

/// A warning line for a section's footer or a row's notes: the triangle and the text in the warning colour.
struct SettingsWarning: View {
    private let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(DS.Color.warningText)
    }
}

/// A note under the section before it, where a grouped form puts a footer.
struct SettingHelper: View {
    let text: LocalizedStringKey
    var body: some View {
        Section {
        } footer: {
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
