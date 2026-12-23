import SwiftUI
import ParolaCore

struct ChatSessionKey: Hashable {
    let entryID: String?
    let hasTranscript: Bool
    var model: LanguageModelProviderChoice = .onDevice
    var remoteAllowed = true
    var servicesRevision = 0
    /// Moves when a trim or a restore swaps the open entry's content.
    var contentID: UUID?
    /// What the chat was built to hide from an online service, so a change of it builds the chat again.
    var hidden: PersonalDataRules?
}

/// One instance per pane, so the Edit menu's item isn't handed a new value on every pass.
@MainActor
@Observable
final class FocusChatComposerAction {
    private(set) var requests = 0
    func callAsFunction() { requests &+= 1 }
}

private struct FocusChatComposerKey: FocusedValueKey {
    typealias Value = FocusChatComposerAction
}

extension FocusedValues {
    var focusChatComposer: FocusChatComposerAction? {
        get { self[FocusChatComposerKey.self] }
        set { self[FocusChatComposerKey.self] = newValue }
    }
}

struct ChatPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.transcriptTextStep) private var textStep
    @AppStorage("chat.searchExpanded", store: DefaultsStore.current) private var isSearchingPersisted: Bool = false
    @State private var loaded: LoadedSession?
    @State private var sessionError: String?
    @State private var turnFailure: AIFailure?
    @State private var displayedHistory: [ChatMessage] = []
    @State private var focusAction = FocusChatComposerAction()
    @State private var isSearching: Bool = false
    @State private var searchQuery: String = ""
    @State private var keepingStopped: Task<Void, Never>?
    @State private var presetRows = ChatPreset.builtIns
    @State private var confirmingClear = false
    @FocusState private var composerFocused: Bool
    @FocusState private var searchFocused: Bool

    var body: some View {
        content
            .background(DS.Palette.page)
            .headerBandPage()
            .task(id: sessionKey) { await rebuildSession() }
            .task { await refreshUserPrompts() }
            .onAppear { isSearching = isSearchingPersisted }
            .onChange(of: isSearching) { _, value in isSearchingPersisted = value }
            .onChange(of: model.chatSearchRequests) { _, _ in beginSearch() }
            .onChange(of: model.transcript?.chatHistory) { _, _ in takeInKeptTurns() }
            .onChange(of: turn?.ending) { _, _ in settleTurn() }
            .focusedSceneValue(\.focusChatComposer, focusAction)
            .onChange(of: focusAction.requests) { _, _ in composerFocused = true }
            .onChange(of: composerFocused) { _, focused in noteComposerFocus(focused) }
            .onDisappear { noteComposerFocus(false) }
            .axBranch("Chat")
    }

    private struct LoadedSession {
        let key: ChatSessionKey
        let session: TranscriptChatSession
    }

    /// Nil from the moment another entry, model or service is picked until the session for it is built.
    private var session: TranscriptChatSession? {
        loaded.flatMap { $0.key == sessionKey ? $0.session : nil }
    }

    private var replies: ChatReplies { model.aiJobs.chatReplies }
    /// The question of this entry still on its way to an answer, or whose end this page hasn't taken in yet.
    private var turn: ChatReplies.Turn? { replies.turn(for: model.selectedEntryID) }
    private var isReplying: Bool { turn?.isReplying == true }
    private var isSending: Bool { isReplying && turn?.isWaiting == true }
    private var input: String {
        get { replies.draft(for: model.selectedEntryID) }
        nonmutating set { replies.setDraft(newValue, for: model.selectedEntryID) }
    }

    private var waitingNote: String? {
        let choice = model.resolvedLanguageModelChoice(for: .chat)
        guard isSending, model.localModels.isBusy(for: choice), let name = model.languageModelServiceName(for: choice) else { return nil }
        return String(localized: "Waiting for \(name) to finish another task.")
    }

    /// Not greyed while the session is built, a moment after the pane opens; a preset picked in that moment does nothing.
    private var presetsDisabled: Bool {
        isReplying
    }

    private func sendPreset(_ prompt: Prompt) {
        guard session != nil, !presetsDisabled else { return }
        send(text: prompt.instructions)
    }

    private func refreshUserPrompts() async {
        presetRows = ChatPreset.rows(for: await model.promptLibrary.userPrompts)
    }

    static let excludedBuiltInIDs: Set<UUID> = [
        UUID(uuidString: "00000000-0000-0000-0000-000000000009")!, // Note
        UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!, // Code comment
        UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!, // Assistant
    ]

    static func presets(userPrompts: [Prompt]) -> [Prompt] {
        Prompt.builtIns.filter { !excludedBuiltInIDs.contains($0.id) } + userPrompts
    }

    static func identifierSlug(_ name: String) -> String {
        name
            .lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .filter { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// Who answers, in Ask Library's words.
    private var answeredBy: String {
        let choice = model.resolvedLanguageModelChoice(for: .chat)
        guard choice != .onDevice else { return String(localized: "Answers come from Apple Intelligence, on this Mac.") }
        return String(localized: "Answers come from \(model.languageModelServiceName(for: choice) ?? model.languageModelLabel(for: choice)).")
    }

    private var toolRow: some View {
        HStack(spacing: DS.Spacing.tight) {
            Text(verbatim: answeredBy)
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .lineLimit(1)
                .axLeaf("Header.Label.Model")
            Spacer(minLength: DS.Spacing.small)
            Button(action: toggleSearch) {
                Image(systemName: "magnifyingglass")
                    .font(DS.Font.bodyStrong)
                    .foregroundStyle(isSearching ? DS.Color.accentInk : DS.Color.secondaryText)
            }
            .buttonStyle(GlyphButtonStyle())
            .help("Search chat (⌘F)")
            .accessibilityLabel(isSearching ? "Hide search" : "Search messages")
            .axLeaf("Header.Button.ToggleSearch")

            Button(role: .destructive) { confirmingClear = true } label: {
                Image(systemName: "trash")
                    .font(DS.Font.bodyStrong)
            }
            .buttonStyle(GlyphButtonStyle())
            .foregroundStyle(DS.Color.secondaryText)
            .help("Clear conversation")
            .disabled(shownHistory.isEmpty || isReplying)
            .accessibilityLabel("Clear conversation")
            .axLeaf("Header.Button.Reset")
            .confirmationDialog("Clear this conversation?", isPresented: $confirmingClear) {
                Button("Clear Conversation", role: .destructive) { resetConversation() }
                    .axLeaf("Header.Button.ConfirmReset")
            } message: {
                Text("The messages can't be brought back.")
            }
        }
        .frame(height: 32)
    }

    private var searchBar: some View {
        HStack(spacing: DS.Spacing.small) {
            BarPill {
                Image(systemName: "magnifyingglass")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                TextField("Filter messages", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .axLeaf("Search.TextField.Query")
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(DS.Font.secondary)
                            .foregroundStyle(DS.Color.secondaryText)
                    }
                    .buttonStyle(GlyphButtonStyle())
                    .help("Clear search")
                    .accessibilityLabel("Clear search")
                    .axLeaf("Search.Button.Clear")
                }
            }

            Button(action: toggleSearch) {
                Image(systemName: "xmark.circle.fill")
                    .font(DS.Font.heading)
                    .foregroundStyle(DS.Color.secondaryText)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.quiet)
            .keyboardShortcut(.escape, modifiers: [])
            .help("Close search")
            .accessibilityLabel("Close search")
            .axLeaf("Search.Button.Close")
        }
        .padding(.bottom, DS.Spacing.small)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    enum Page: Equatable {
        case unavailable(String)
        case noTranscript
        case conversation
    }

    /// Keyed to the transcript, not the session: the session lands a moment after the pane opens, and until then "No Transcript" flashed in its place.
    static func page(hasTranscript: Bool, sessionError: String?) -> Page {
        if let sessionError { return .unavailable(sessionError) }
        return hasTranscript ? .conversation : .noTranscript
    }

    /// The saved conversation until the session that loads it lands.
    static func shownHistory(sessionReady: Bool, loaded: [ChatMessage], saved: [ChatMessage]?) -> [ChatMessage] {
        sessionReady ? loaded : saved ?? []
    }

    private var history: [ChatMessage] {
        Self.shownHistory(sessionReady: session != nil, loaded: displayedHistory, saved: model.transcript?.chatHistory)
    }

    /// The turn while the history doesn't hold it yet.
    private var openTurn: ChatReplies.Turn? {
        turn.flatMap { turn in history.contains { $0.id == turn.question.id } ? nil : turn }
    }

    private var shownHistory: [ChatMessage] {
        history + (openTurn.map { [$0.question] } ?? [])
    }

    @ViewBuilder
    private var content: some View {
        switch Self.page(hasTranscript: model.transcript != nil, sessionError: sessionError) {
        case .unavailable(let error):
            ChatUnavailable(message: error)
        case .noTranscript:
            ChatEmpty()
        case .conversation:
            VStack(spacing: 0) {
                if startsConversation {
                    emptyConversation
                } else {
                    ChatMessageList(
                        history: shownHistory,
                        live: openTurn?.live,
                        searchQuery: searchQuery,
                        isSearching: isSearching,
                        isSending: isSending,
                        failure: turnFailure,
                        waitingNote: waitingNote
                    ) {
                        VStack(spacing: 0) {
                            toolRow
                            if isSearching { searchBar }
                            if model.transcript?.isStaleAfterTrim(.chat) == true {
                                TrimStaleNote(part: .chat)
                                    .readingColumnFrame(textStep)
                                    .padding(.bottom, DS.Spacing.small)
                            }
                        }
                    }
                }
                composer
            }
        }
    }

    private var startsConversation: Bool {
        shownHistory.isEmpty
    }

    private var emptyConversation: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                TranscriptTitleHeading()
                if let turnFailure { ChatTurnFailure(failure: turnFailure) }
            }
            .readingColumnFrame(textStep)
            ChatEmptyState(presets: presetRows, isDisabled: presetsDisabled, onSend: sendPreset)
                .readingColumnFrame(textStep)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var composer: some View {
        ChatComposer(
            input: draft(of: model.selectedEntryID),
            isReplying: isReplying,
            isSendDisabled: isSendDisabled,
            focused: $composerFocused,
            onSend: send,
            onStop: stopReply,
            onDrop: { urls in
                attachFiles(urls)
                return !urls.isEmpty
            }
        ) {
            ComposerPromptsMenu(presets: presetRows, isDisabled: presetsDisabled, onSend: sendPreset)
        }
    }

    /// Bound to the entry it was made for, so a late write from the field can't land in the next one's draft.
    private func draft(of entryID: LibraryEntry.ID?) -> Binding<String> {
        Binding(get: { replies.draft(for: entryID) }, set: { replies.setDraft($0, for: entryID) })
    }

    private func noteComposerFocus(_ focused: Bool) {
        if model.chatComposerHasFocus != focused { model.chatComposerHasFocus = focused }
    }

    private var isSendDisabled: Bool {
        Self.isSendDisabled(input: input, isReplying: isReplying)
    }

    /// A message sent while a reply streams would cut that reply off, so the draft waits until it ends.
    static func isSendDisabled(input: String, isReplying: Bool) -> Bool {
        input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isReplying
    }

    private var sessionKey: ChatSessionKey { model.chatSessionKey }

    private func beginSearch() {
        if !isSearching {
            withAnimation(.easeOut(duration: 0.18)) { isSearching = true }
        }
        searchFocused = true
    }

    private func toggleSearch() {
        withAnimation(.easeOut(duration: 0.18)) {
            isSearching.toggle()
        }
        if isSearching {
            searchFocused = true
        } else {
            searchQuery = ""
            searchFocused = false
        }
    }

    private func rebuildSession() async {
        let key = sessionKey
        replies.endOutdated(by: key)
        keepingStopped = nil
        sessionError = nil
        turnFailure = nil
        loaded = nil
        displayedHistory = []
        guard let transcript = model.transcript else { return }
        let load = await Self.loadSession(key: key, currentKey: { sessionKey }) {
            try await model.makeChatSession(transcript: transcript, history: transcript.chatHistory ?? [], entryID: model.selectedEntryID)
        }
        switch load {
        case .ready(let built, let history)?:
            loaded = LoadedSession(key: key, session: built)
            displayedHistory = history
            settleTurn()
            takeInKeptTurns()
        case .failed(let message)?:
            sessionError = message
        case nil:
            return
        }
    }

    enum SessionLoad {
        case ready(TranscriptChatSession, history: [ChatMessage])
        case failed(String)
    }

    /// Nil when the pane moved to another entry while the session was built: installing it would answer, and record, into the wrong entry.
    static func loadSession(
        key: ChatSessionKey,
        currentKey: () -> ChatSessionKey,
        build: () async throws -> TranscriptChatSession
    ) async -> SessionLoad? {
        do {
            let built = try await build()
            guard !Task.isCancelled, key == currentKey() else { return nil }
            let history = await built.history
            guard !Task.isCancelled, key == currentKey() else { return nil }
            return .ready(built, history: history)
        } catch {
            guard !Task.isCancelled, key == currentKey() else { return nil }
            return .failed(FailureText.cardMessage(for: error))
        }
    }

    /// A reply asked for before this pane opened shows once its entry holds it, and the next question is asked after it.
    private func takeInKeptTurns() {
        guard let session, !isReplying, let stored = model.transcript?.chatHistory else { return }
        let shown = Set(displayedHistory.map(\.id))
        let missed = Self.turns(in: stored).filter { !shown.contains($0.question.id) }
        guard !missed.isEmpty else { return }
        let kept = Set(stored.map(\.id))
        displayedHistory = stored + displayedHistory.filter { !kept.contains($0.id) }
        record(missed, in: session, after: keepingStopped)
    }

    /// Takes in how this entry's question ended: the answer joins the conversation, a question without one goes back to the composer.
    private func settleTurn() {
        guard let session, let turn, let ending = turn.ending else { return }
        replies.forget(turn)
        switch ending {
        case .answered(let reply):
            if model.appIsActive() { announce(ChatMarkdown.spoken(ChatMarkdown.blocks(reply.text))) }
            takeInKeptTurns()
            guard !displayedHistory.contains(where: { $0.id == turn.question.id }) else { return }
            displayedHistory += [turn.question, reply]
            record([(turn.question, reply)], in: session, after: keepingStopped)
        case .unanswered(let failure):
            giveBack(turn.question)
            turnFailure = failure
            if let failure, model.appIsActive() { announce(failure.message, priority: .high) }
            takeInKeptTurns()
        }
    }

    /// The next question is asked after these turns; one the session already holds is left as it is.
    private func record(_ turns: [(question: ChatMessage, reply: ChatMessage)], in session: TranscriptChatSession, after earlier: Task<Void, Never>?) {
        keepingStopped = Task {
            await earlier?.value
            for turn in turns { _ = await session.keepStopped(question: turn.question, reply: turn.reply) }
        }
    }

    private static func turns(in history: [ChatMessage]) -> [(question: ChatMessage, reply: ChatMessage)] {
        zip(history, history.dropFirst())
            .filter { $0.role == .user && $1.role == .assistant }
            .map { (question: $0, reply: $1) }
    }

    private func resetConversation() {
        guard let session else { return }
        if let turn { replies.forget(turn) }
        turnFailure = nil
        let entryID = model.selectedEntryID
        let keeping = keepingStopped
        Task {
            await keeping?.value
            await session.clearHistory()
            let updated = await session.history
            guard entryID == model.selectedEntryID else { return }
            displayedHistory = updated
            model.recordChat(history: updated, for: entryID)
        }
    }

    private func attachFiles(_ urls: [URL]) {
        let readable = urls.filter { ChatAttachment.isReadableTextFile($0) }
        guard !readable.isEmpty else { return }
        let draft = draft(of: model.selectedEntryID)
        Task {
            for url in readable {
                let raw = try? await OffMain.io { () -> String in
                    let needsScope = url.startAccessingSecurityScopedResource()
                    defer { if needsScope { url.stopAccessingSecurityScopedResource() } }
                    return try String(contentsOf: url, encoding: .utf8)
                }
                guard let raw else { continue }
                draft.wrappedValue = ChatAttachment.attach(
                    input: draft.wrappedValue,
                    filename: url.lastPathComponent,
                    content: raw,
                    maxCharacters: ChatAttachment.maxCharacters(messageLimit: session?.messageCharacterLimit, input: draft.wrappedValue)
                )
            }
            composerFocused = true
        }
    }

    private func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, session != nil, !isReplying else { return }
        input = ""
        send(text: text)
    }

    private func stopReply() {
        guard let turn, turn.isReplying else { return }
        let stopped = replies.stop(turn)
        switch stopped.outcome {
        case .keep(let reply):
            displayedHistory += [turn.question, reply]
            if let session { record([(turn.question, reply)], in: session, after: stopped.saved) }
        case .unanswered:
            giveBack(turn.question)
            takeInKeptTurns()
        }
    }

    private func giveBack(_ question: ChatMessage) {
        let taken = ChatReplies.takingBack(question, from: displayedHistory, draft: input)
        displayedHistory = taken.history
        input = taken.draft
    }

    /// Leaves the composer draft untouched — a preset send must not clobber what the user was typing.
    private func send(text raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let session, !isReplying else { return }
        turnFailure = nil
        let question = ChatMessage(role: .user, text: text)
        replies.ask(question, for: sessionKey, in: session, after: keepingStopped) { [weak model] turn, entryID in
            model?.keepChat(turn, for: entryID)
        }
    }
}
