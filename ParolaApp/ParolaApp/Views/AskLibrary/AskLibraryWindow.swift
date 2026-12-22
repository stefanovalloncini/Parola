import AppKit
import SwiftUI
import ParolaCore

/// Questions across many recordings: a scope, the conversation with its [n] links, and the field to ask in.
struct AskLibraryWindow: View {
    @Environment(AppModel.self) private var model
    @State private var pendingService: AIServiceConfig?
    @FocusState private var fieldFocused: Bool

    private var ask: AskLibraryModel { model.askLibrary }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            conversation
            Divider()
            composer
        }
        .frame(minWidth: 520, minHeight: 420)
        .background(DS.Palette.surface)
        .task { model.refreshAIAvailability() }
        .onAppear { fieldFocused = true }
        .sheet(item: $pendingService) { service in
            RemoteAIAcknowledgementSheet(
                serviceName: service.name,
                onAccept: {
                    model.acknowledgeRemoteAI()
                    model.setLanguageModel(service.choice, for: .libraryQuestions)
                    pendingService = nil
                },
                onCancel: { pendingService = nil }
            )
        }
        .axBranch("AskLibrary")
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.snug) {
            HStack(spacing: DS.Spacing.small) {
                AskLibraryScopePicker()
                Spacer(minLength: DS.Spacing.small)
                if ask.scope != .all {
                    runPromptMenu
                }
                Button("Copy Answer") { copyLastAnswer() }
                    .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                    .disabled(lastAnswer == nil)
                    .axLeaf("Button.CopyAnswer")
                Button("Clear") { ask.clear() }
                    .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                    .disabled(ask.turns.isEmpty)
                    .axLeaf("Button.Clear")
            }
            Text(verbatim: modelLine)
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if let reason = model.libraryQuestionsUnavailableReason {
                unavailable(reason)
            }
        }
        .padding(DS.Spacing.regular)
    }

    private var modelLine: String {
        let choice = model.resolvedLanguageModelChoice(for: .libraryQuestions)
        guard choice != .onDevice else {
            return String(localized: "Answers come from Apple Intelligence, on this Mac.")
        }
        let name = model.aiService(for: choice)?.name ?? model.languageModelLabel(for: choice)
        guard choice.isRemote else { return String(localized: "Answers come from \(name).") }
        return String(localized: "Answers come from \(name). The passages each question finds are sent to it.")
    }

    private func unavailable(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            Label { Text(verbatim: reason) } icon: { Image(systemName: "exclamationmark.triangle") }
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.warningText)
            if let service = model.libraryQuestionsOfferedService {
                Button("Use \(service.name) for Library Questions") { use(service) }
                    .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                    .axLeaf("Button.UseService")
                Group {
                    if service.choice.isRemote {
                        Text("The passages each question finds are sent to \(service.name).")
                    } else {
                        Text("\(service.name) answers instead of Apple Intelligence.")
                    }
                }
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
            } else {
                OpenAISettingsButton(leaf: "Button.OpenAISettings")
            }
        }
    }

    private func use(_ service: AIServiceConfig) {
        guard model.needsRemoteAIAcknowledgement(for: service.choice) else {
            model.setLanguageModel(service.choice, for: .libraryQuestions)
            return
        }
        pendingService = service
    }

    private var runPromptMenu: some View {
        Menu("Run Prompt") {
            ForEach(model.promptsOverEntries) { prompt in
                Button(prompt.displayName()) { ask.run(prompt) }
            }
        }
        .menuStyle(.button)
        .fixedSize()
        .disabled(ask.isRunning || model.libraryQuestionsUnavailableReason != nil)
        .axLeaf("Menu.RunPrompt")
    }

    // MARK: - Conversation

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DS.Spacing.large) {
                    if ask.turns.isEmpty {
                        emptyState
                    }
                    ForEach(ask.turns) { turn in
                        AskLibraryTurnView(turn: turn, isRunning: ask.isRunning && turn.id == ask.turns.last?.id)
                            .id(turn.id)
                    }
                }
                .padding(DS.Spacing.large)
            }
            .onChange(of: ask.turns) { _, turns in
                guard let last = turns.last else { return }
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            Text("Ask about what was said in your recordings.")
                .font(DS.Font.bodyStrong)
                .foregroundStyle(DS.Color.primaryText)
            Text("Parola finds the passages that hold your question's words and answers from them. Each [1] opens the recording at that line.")
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Composer

    private var composer: some View {
        @Bindable var ask = ask
        return HStack(spacing: DS.Spacing.small) {
            TextField("Ask a question", text: $ask.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(DS.Font.body)
                .lineLimit(1...4)
                .focused($fieldFocused)
                .onSubmit { ask.ask() }
                .fieldChrome(focused: fieldFocused)
                .accessibilityLabel("Question")
                .axLeaf("TextField.Question")
            if ask.isRunning {
                Button("Stop") { ask.stop() }
                    .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                    .axLeaf("Button.Stop")
            } else {
                Button("Ask") { ask.ask() }
                    .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
                    .keyboardShortcut(.defaultAction)
                    .disabled(ask.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || model.libraryQuestionsUnavailableReason != nil)
                    .axLeaf("Button.Ask")
            }
        }
        .padding(DS.Spacing.regular)
    }

    private var lastAnswer: LibraryAnswer? {
        ask.turns.last(where: { $0.answer?.foundNothing == false })?.answer
    }

    private func copyLastAnswer() {
        guard let lastAnswer else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(AskLibraryModel.copyText(lastAnswer), forType: .string)
    }
}

/// One question and what came back: the answer with its [n] as links, then its sources.
struct AskLibraryTurnView: View {
    @Environment(AppModel.self) private var model
    let turn: AskLibraryModel.Turn
    let isRunning: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            Text(verbatim: turn.question)
                .font(DS.Font.bodyStrong)
                .foregroundStyle(DS.Color.primaryText)
                .textSelection(.enabled)
            if let answer = turn.answer {
                if answer.foundNothing {
                    Text("No recording in this scope holds the words of your question. Try other words, or a wider scope.")
                        .font(DS.Font.body)
                        .foregroundStyle(DS.Color.secondaryText)
                } else {
                    ChatReplyText(blocks: Self.linked(answer))
                        .environment(\.openURL, OpenURLAction { url in
                            guard let citation = Self.citation(for: url, in: answer) else { return .systemAction }
                            model.openCitation(citation)
                            return .handled
                        })
                    sources(answer)
                }
            } else if let failure = turn.failure {
                Label { Text(verbatim: failure.message) } icon: { Image(systemName: "exclamationmark.triangle") }
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.warningText)
                if failure.opensSettings {
                    OpenAISettingsButton(leaf: "Button.OpenAISettings")
                        .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                }
            } else if isRunning {
                ChatThinkingIndicator(isActive: true)
                    .accessibilityLabel("Answering")
            }
        }
    }

    private func sources(_ answer: LibraryAnswer) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            ForEach(answer.citations) { citation in
                Button { model.openCitation(citation) } label: {
                    Text(verbatim: "[\(citation.number)] \(citation.title) · \(Timecode.format(citation.start))")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.accentInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(QuietButtonStyle(reach: CGSize(width: 4, height: 2)))
                .help("Open the recording at this line")
                .axLeaf("Button.Source.\(citation.number)")
            }
        }
    }

    static let citationScheme = "parola-citation"

    /// The answer as the chat shows a reply, with every [n] that names a source made a link to it.
    static func linked(_ answer: LibraryAnswer) -> [ChatMarkdown.Block] {
        let cited = Set(answer.citations.map(\.number))
        return ChatMarkdown.blocks(answer.text) { linking(cited, in: $0) }
    }

    private static func linking(_ cited: Set<Int>, in words: AttributedString) -> AttributedString {
        var text = words
        let plain = String(text.characters)
        var cursor = text.startIndex
        for match in plain.matches(of: /\[(\d+)(?:\s*[,;]\s*\d+)*\]/) {
            guard let range = text[cursor...].range(of: String(match.output.0)) else { continue }
            cursor = range.upperBound
            guard let number = Int(match.output.1), cited.contains(number) else { continue }
            text[range].link = URL(string: "\(citationScheme)://\(number)")
        }
        return text
    }

    static func citation(for url: URL, in answer: LibraryAnswer) -> LibraryCitation? {
        guard url.scheme == citationScheme, let number = url.host().flatMap(Int.init) else { return nil }
        return answer.citations.first { $0.number == number }
    }
}

/// Which recordings the questions read: the whole library, a folder, a person, recent days, or the ones picked in the list.
struct AskLibraryScopePicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let ask = model.askLibrary
        Picker("Recordings", selection: Binding(get: { ask.scope }, set: { ask.setScope($0) })) {
            Text("Whole Library").tag(AskLibraryModel.ScopeChoice.all)
            if case .entries(let ids) = ask.scope {
                Text("Picked in the List (\(ids.count))").tag(ask.scope)
            }
            Divider()
            ForEach(AskLibraryModel.dayRanges, id: \.self) { days in
                Text("Last \(days) Days").tag(AskLibraryModel.ScopeChoice.lastDays(days))
            }
            let folders = model.libraryFolders.paths()
            if !folders.isEmpty {
                Divider()
                ForEach(folders, id: \.folder.id) { folder in
                    Text(verbatim: folder.path).tag(AskLibraryModel.ScopeChoice.folder(folder.folder.id))
                }
            }
            if !model.peopleController.people.isEmpty {
                Divider()
                ForEach(model.peopleController.people) { person in
                    Text(verbatim: person.name).tag(AskLibraryModel.ScopeChoice.person(person.id))
                }
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .axLeaf("Picker.Scope")
    }
}
