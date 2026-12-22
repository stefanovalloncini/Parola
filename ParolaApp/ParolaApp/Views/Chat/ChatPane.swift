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
    @State private var session: TranscriptChatSession?
    @State private var sessionError: String?
    @State private var turnError: String?
    @State private var input: String = ""
    @State private var isSending: Bool = false
    @State private var isReplying: Bool = false
    @State private var displayedHistory: [ChatMessage] = []
    @State private var liveReply = LiveReply()
    @State private var focusAction = FocusChatComposerAction()
    @State private var isSearching: Bool = false
    @State private var searchQuery: String = ""
    @State private var sendTask: Task<Void, Never>?
    @State private var liveTurn: LiveTurn?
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
            .focusedSceneValue(\.focusChatComposer, focusAction)
            .onChange(of: focusAction.requests) { _, _ in composerFocused = true }
            .onChange(of: composerFocused) { _, focused in noteComposerFocus(focused) }
            .onDisappear { noteComposerFocus(false) }
            .axBranch("Chat")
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

    private var toolRow: some View {
        HStack(spacing: DS.Spacing.tight) {
            Spacer(minLength: 0)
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
            .buttonStyle(.plain)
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

    private var shownHistory: [ChatMessage] {
        Self.shownHistory(sessionReady: session != nil, loaded: displayedHistory, saved: model.transcript?.chatHistory)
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
                        live: liveReply,
                        searchQuery: searchQuery,
                        isSearching: isSearching,
                        isSending: isSending,
                        failure: turnError,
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
        shownHistory.isEmpty && liveReply.replyID == nil && !isSending
    }

    private var emptyConversation: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                TranscriptTitleHeading()
                if let turnError { ChatTurnFailure(message: turnError) }
            }
            .readingColumnFrame(textStep)
            ChatEmptyState(presets: presetRows, isDisabled: presetsDisabled, onSend: sendPreset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var composer: some View {
        ChatComposer(
            input: $input,
            presets: presetRows,
            presetsDisabled: presetsDisabled,
            isReplying: isReplying,
            isSendDisabled: isSendDisabled,
            focused: $composerFocused,
            onSend: send,
            onStop: stopReply,
            onPreset: sendPreset,
            onDrop: { urls in
                attachFiles(urls)
                return !urls.isEmpty
            }
        )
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
        sendTask?.cancel()
        sendTask = nil
        liveTurn = nil
        liveReply.end()
        keepingStopped = nil
        isSending = false
        isReplying = false
        sessionError = nil
        turnError = nil
        session = nil
        displayedHistory = []
        guard let transcript = model.transcript else { return }
        let loaded = await Self.loadSession(key: sessionKey, currentKey: { sessionKey }) {
            try await model.makeChatSession(transcript: transcript, history: transcript.chatHistory ?? [], entryID: model.selectedEntryID)
        }
        switch loaded {
        case .ready(let built, let history)?:
            session = built
            displayedHistory = history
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
        let earlier = keepingStopped
        keepingStopped = Task {
            await earlier?.value
            for turn in missed { _ = await session.keepStopped(question: turn.question, reply: turn.reply) }
        }
    }

    private static func turns(in history: [ChatMessage]) -> [(question: ChatMessage, reply: ChatMessage)] {
        zip(history, history.dropFirst())
            .filter { $0.role == .user && $1.role == .assistant }
            .map { (question: $0, reply: $1) }
    }

    private func resetConversation() {
        guard let session else { return }
        sendTask?.cancel()
        sendTask = nil
        liveTurn = nil
        liveReply.end()
        isSending = false
        isReplying = false
        turnError = nil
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
        Task {
            for url in readable {
                let raw = try? await OffMain.io { () -> String in
                    let needsScope = url.startAccessingSecurityScopedResource()
                    defer { if needsScope { url.stopAccessingSecurityScopedResource() } }
                    return try String(contentsOf: url, encoding: .utf8)
                }
                guard let raw else { continue }
                input = ChatAttachment.attach(
                    input: input,
                    filename: url.lastPathComponent,
                    content: raw,
                    maxCharacters: ChatAttachment.maxCharacters(messageLimit: session?.messageCharacterLimit, input: input)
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
        sendTask?.cancel()
        sendTask = nil
        isSending = false
        isReplying = false
        guard let live = liveTurn, let session else { return }
        liveTurn = nil
        let said = liveReply.said
        liveReply.end()
        switch Self.stoppedTurn(live, said: said) {
        case .keep(let reply):
            displayedHistory.append(reply)
            let entryID = model.selectedEntryID
            keepingStopped = Task {
                let kept = await session.keepStopped(question: live.question, reply: reply)
                guard let turn = Self.turns(in: kept).first(where: { $0.question.id == live.question.id }) else { return }
                model.keepChat([turn.question, turn.reply], for: entryID)
            }
        case .unanswered:
            giveBack(live.question)
            takeInKeptTurns()
        }
    }

    struct LiveTurn {
        let question: ChatMessage
        let replyID: UUID
    }

    enum StoppedTurn: Equatable {
        case keep(ChatMessage)
        case unanswered
    }

    static func takingBack(_ question: ChatMessage, from history: [ChatMessage], draft: String) -> (history: [ChatMessage], draft: String) {
        let blank = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return blank ? (history.filter { $0.id != question.id }, question.text) : (history, draft)
    }

    private func giveBack(_ question: ChatMessage) {
        let taken = Self.takingBack(question, from: displayedHistory, draft: input)
        displayedHistory = taken.history
        input = taken.draft
    }

    /// A stopped reply stays with the words it had said; one stopped before its first word hands the question back.
    static func stoppedTurn(_ live: LiveTurn, said raw: String) -> StoppedTurn {
        let said = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return said.isEmpty ? .unanswered : .keep(ChatMessage(id: live.replyID, role: .assistant, text: said))
    }

    /// Leaves the composer draft untouched — a preset send must not clobber what the user was typing.
    private func send(text raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let session, !isReplying else { return }
        isSending = true
        isReplying = true
        turnError = nil
        let entryID = model.selectedEntryID
        let opened = model.openTranscriptID
        let question = ChatMessage(role: .user, text: text)
        let liveID = UUID()
        displayedHistory.append(question)
        liveTurn = LiveTurn(question: question, replyID: liveID)
        let keeping = keepingStopped
        sendTask = Task {
            defer {
                if !Task.isCancelled, entryID == model.selectedEntryID {
                    isSending = false
                    isReplying = false
                    liveTurn = nil
                    liveReply.end()
                    takeInKeptTurns()
                }
            }
            // A reply stopped just before must be in the history this question is asked after.
            await keeping?.value
            var started = false
            do {
                try await model.aiJobs.counting {
                    for try await event in session.stream(text, id: question.id) {
                        guard !Task.isCancelled else { return }
                        switch event {
                        case .delta(let delta):
                            guard entryID == model.selectedEntryID else { continue }
                            if !started {
                                started = true
                                isSending = false
                            }
                            liveReply.append(delta, replyID: liveID)
                        case .completed(let reply):
                            liveTurn = nil
                            model.keepChat([question, reply], for: model.entryID(of: opened))
                            guard entryID == model.selectedEntryID else { return }
                            displayedHistory = await session.history
                            liveReply.end(ifHolding: liveID)
                        }
                    }
                }
            } catch {
                guard !Task.isCancelled, entryID == model.selectedEntryID else { return }
                liveReply.end()
                giveBack(question)
                turnError = FailureText.cardMessage(for: error)
            }
        }
    }
}
