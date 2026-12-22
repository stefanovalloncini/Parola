import SwiftUI
import ParolaCore

/// Chapters, action items and every prompt that reads a transcript, in one menu.
struct AskAIMenu: View {
    @Environment(AppModel.self) private var model
    @State private var userPrompts: [Prompt] = []

    var body: some View {
        ToolbarMenuButton(title: String(localized: "Ask AI"), leaf: "Toolbar.Transcript.Menu.AskAI", prepare: loadPrompts) {
            AskAIItems(userPrompts: userPrompts)
        } face: {
            Label {
                Text("Ask AI")
            } icon: {
                if model.isRunningPrompt {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "sparkles")
                }
            }
        }
        .modifier(AskAIMenuHelp(
            isRunning: model.isRunningPrompt,
            unavailableReason: model.isAIAvailable(for: .prompts) ? nil : model.aiUnavailableReason
        ))
        .task { model.refreshAIAvailability() }
    }

    /// Read on every press, so prompts added or renamed in Settings show up.
    private func loadPrompts() async {
        model.refreshAIAvailability()
        userPrompts = await model.promptLibrary.userPrompts
    }
}

/// Ask AI's items: Stop Prompt while one runs, why AI is off, then chapters, action items and the prompts, under a header for what they do.
struct AskAIItems: View {
    @Environment(AppModel.self) private var model
    let userPrompts: [Prompt]

    var body: some View {
        Group {
            if model.isRunningPrompt {
                Section {
                    Button { model.stopAIRun(.prompt) } label: { Label("Stop Prompt", systemImage: "stop.circle") }
                        .axLeaf("Toolbar.Transcript.MenuItem.StopPrompt")
                }
            }
            if !model.isAIAvailable(for: .prompts), let reason = model.aiUnavailableReason {
                Section {
                    Text(verbatim: reason)
                    OpenAISettingsButton(leaf: "Toolbar.Transcript.MenuItem.OpenAISettings", symbol: "gearshape")
                }
            }
            Section("Find") {
                Button { runInInspector(.chapters, model.extractSmartChapters) } label: { Label(chaptersTitle, systemImage: "list.bullet.rectangle") }
                    .disabled(!model.isAIAvailable(for: .summary))
                    .axLeaf("Toolbar.Transcript.MenuItem.Chapters")
                Button { runInInspector(.actionItems, model.extractActionItems) } label: { Label("Find Action Items", systemImage: "checklist") }
                    .disabled(!model.isAIAvailable(for: .prompts))
                    .axLeaf("Toolbar.Transcript.MenuItem.ActionItems")
                Button {
                    runInInspector(.people) { model.peopleController.nameSuggester.suggestNamesForOpenEntry() }
                } label: {
                    Label("Suggest Names", systemImage: NameSuggestionMark.symbol)
                }
                .disabled(!model.peopleController.nameSuggester.canSuggestForOpenEntry)
                .axLeaf("Toolbar.Transcript.MenuItem.SuggestNames")
                builtInButtons(Self.find)
            }
            Section("Reshape") {
                builtInButtons(Self.reshape)
                Button { model.generateYouTubeChapters() } label: { Label("YouTube Chapters", systemImage: "play.rectangle") }
                    .disabled(promptsHeldBack)
                    .axLeaf("Toolbar.Transcript.MenuItem.YouTubeChapters")
            }
            Section("Rewrite") {
                builtInButtons(Self.rewrite)
            }
            Section("Translate") {
                builtInButtons(Self.translate)
            }
            if !userPrompts.isEmpty {
                Section("Your Prompts") {
                    ForEach(userPrompts) { prompt in
                        Button { model.runPrompt(prompt) } label: { Label(prompt.name, systemImage: "text.bubble") }
                            .axLeaf("Toolbar.Transcript.MenuItem.UserPrompt.\(Self.identifierSlug(prompt.name))")
                    }
                    .disabled(promptsHeldBack)
                }
            }
            Section {
                Button { model.openSettings(route: .prompts) } label: { Label("Manage Prompts…", systemImage: SettingsRoute.prompts.symbol) }
                    .axLeaf("Toolbar.Transcript.MenuItem.ManagePrompts")
            }
        }
        .menuIcons()
    }

    private var chaptersTitle: String {
        model.smartChapters.isEmpty ? String(localized: "Generate Chapters") : String(localized: "Regenerate Chapters")
    }

    private var promptsHeldBack: Bool {
        !model.isAIAvailable(for: .prompts) || model.isRunningPrompt
    }

    private func builtInButtons(_ rows: [BuiltInRow]) -> some View {
        ForEach(rows) { row in
            Button { model.runPrompt(row.prompt) } label: { Label(row.prompt.displayName(), systemImage: row.symbol) }
                .axLeaf("Toolbar.Transcript.MenuItem.BuiltinPrompt.\(Self.identifierSlug(row.prompt.name))")
        }
        .disabled(promptsHeldBack)
    }

    /// Chapters and action items land in the inspector, so a run started here opens it at its section.
    private func runInInspector(_ section: InspectorAnchor, _ run: () -> Void) {
        model.revealInInspector(section)
        run()
    }

    struct BuiltInRow: Identifiable {
        let prompt: Prompt
        let symbol: String
        var id: UUID { prompt.id }
    }

    /// The built-ins that read a transcript, by what they do. Action items is Find Action Items' row, and the ones that shape a dictation stay out, as in Chat.
    static let find = rows([
        ("Highlight key points", "highlighter"),
        ("Extract questions", "questionmark.bubble"),
        ("Extract statistics", "chart.bar"),
        ("Identify emotions", "theatermasks"),
    ])
    static let reshape = rows([
        ("Bullet points", "list.bullet"),
        ("Split into paragraphs", "paragraphsign"),
        ("Follow-up email", "envelope"),
        ("Generate FAQ", "questionmark.text.page"),
        ("Create a mind map", "point.3.connected.trianglepath.dotted"),
    ])
    static let rewrite = rows([
        ("Cleanup", "wand.and.stars"),
        ("Professional tone", "briefcase"),
        ("Concise", "rectangle.compress.vertical"),
        ("Casual", "face.smiling"),
        ("Paraphrase", "arrow.triangle.2.circlepath"),
    ])
    static let translate = rows([
        ("Translate to English", "translate"),
        ("Translate to Italian", "translate"),
    ])

    private static func rows(_ entries: [(name: String, symbol: String)]) -> [BuiltInRow] {
        entries.compactMap { entry in
            Prompt.builtIns.first { $0.name == entry.name }.map { BuiltInRow(prompt: $0, symbol: entry.symbol) }
        }
    }

    private static func identifierSlug(_ name: String) -> String {
        name
            .lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .filter { $0.isLetter || $0.isNumber || $0 == "_" }
    }
}

struct AskAIMenuHelp: ViewModifier {
    let isRunning: Bool
    let unavailableReason: String?

    func body(content: Content) -> some View {
        if let unavailableReason {
            content.help(Text(verbatim: unavailableReason))
        } else {
            content.help(isRunning ? "Running prompt…" : "Chapters, action items and prompts")
        }
    }
}
