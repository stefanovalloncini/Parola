import SwiftUI
import ParolaCore

struct ChatSheet: View {
    let entry: LibraryEntry
    let transcript: Transcript
    /// Gets the transcript as the library holds it after a save.
    var onSave: ((Transcript) -> Void)? = nil
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var session: TranscriptChatSession?
    @State private var sessionError: String?
    @State private var turnError: String?
    /// The question being answered, and as much of the answer as has come.
    @State private var asked: ChatMessage?
    @State private var reply = ""
    @State private var answering: Task<Void, Never>?
    @State private var displayedHistory: [ChatMessage] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack {
            Group {
                if let error = sessionError, displayedHistory.isEmpty {
                    ContentUnavailableView(
                        "Chat unavailable",
                        systemImage: "exclamationmark.bubble",
                        description: Text(error)
                    )
                } else if session == nil, displayedHistory.isEmpty {
                    ProgressView()
                } else {
                    messages
                        .safeAreaBar(edge: .bottom) {
                            if session != nil { composer } else if let sessionError { whyNotNow(sessionError) }
                        }
                        .scrollEdgeEffectStyle(.hard, for: .bottom)
                }
            }
            .navigationTitle("Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .task(id: transcript.chatHistory?.last?.id) { await rebuildSession() }
        .onChange(of: model.intelligence.obstacle) { _, _ in Task { await rebuildSession() } }
    }

    private var isSending: Bool { asked != nil }

    private static let newest = "newest"

    private static let suggestions: [(title: LocalizedStringResource, prompt: String)] = [
        ("Summary", "Summarize this transcript."),
        ("Action Items", "List the action items from this transcript."),
        ("Key Decisions", "List the key decisions made in this transcript."),
    ]

    @ViewBuilder
    private var messages: some View {
        if displayedHistory.isEmpty, !isSending {
            emptyState
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DS.Spacing.regular) {
                        ForEach(displayedHistory) { msg in
                            ChatBubble(message: msg)
                                .id(msg.id)
                                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        }
                        if let asked {
                            ChatBubble(message: asked)
                                .transition(.opacity)
                            Group {
                                if ChatBubble.displayText(reply).isEmpty {
                                    ChatBubble.thinking
                                } else {
                                    ChatBubble(message: ChatMessage(id: asked.id, role: .assistant, text: reply))
                                }
                            }
                            .id(Self.newest)
                        } else if let turnError {
                            Label {
                                Text(verbatim: turnError)
                            } icon: {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, DS.Spacing.regular)
                        }
                    }
                    .padding(DS.Layout.screenMargin)
                    .animation(reduceMotion ? DS.Motion.crossfade : DS.Motion.takeEntry, value: displayedHistory.count)
                }
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .onChange(of: asked?.id) { _, id in
                    if id != nil { withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(Self.newest, anchor: .bottom) } }
                }
                .onChange(of: displayedHistory.count) { _, _ in
                    if let last = displayedHistory.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            Spacer()
            Image(systemName: "bubble.left.and.text.bubble.right")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Ask anything about this transcript.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.top, DS.Spacing.regular)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Spacing.small) { suggestionChips }
                VStack(spacing: typeSize.isAccessibilitySize ? DS.Spacing.small : 0) { suggestionChips }
            }
            .padding(.top, DS.Spacing.large)
            .padding(.horizontal, DS.Layout.screenMargin)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var suggestionChips: some View {
        ForEach(Self.suggestions.indices, id: \.self) { index in
            FilterChip(title: String(localized: Self.suggestions[index].title), isSelected: false) {
                send(Self.suggestions[index].prompt)
            }
        }
    }

    /// In the composer's place under a chat that can be read and not gone on with.
    private func whyNotNow(_ reason: String) -> some View {
        Text(verbatim: reason)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, DS.Layout.screenMargin)
            .padding(.vertical, DS.Spacing.regular)
    }

    private var composer: some View {
        @Bindable var drafts = model.chatDrafts
        return HStack(alignment: .bottom, spacing: DS.Spacing.small) {
            TextField("Ask about this transcript…", text: $drafts[entry.id], axis: .vertical)
                .lineLimit(1...5)
                .submitLabel(.send)
                // In a field that grows, the Send key types a line break and submits nothing.
                .onChange(of: drafts[entry.id]) { before, now in
                    guard now == before + "\n" else { return }
                    drafts[entry.id] = before
                    send()
                }
            Button { isSending ? answering?.cancel() : send() } label: {
                Image(systemName: isSending ? "stop.fill" : "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(isSendDisabled ? Color.secondary : DS.Color.onAccent)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(isSendDisabled ? Color(.tertiarySystemFill) : DS.Color.accentFill))
            }
            .accessibilityLabel(isSending ? Text("Stop") : Text("Send"))
            .disabled(isSendDisabled)
        }
        .padding(.leading, 14)
        .padding(.trailing, DS.Spacing.snug)
        .padding(.vertical, DS.Spacing.snug)
        .background(Capsule(style: .continuous).fill(Color(.secondarySystemFill)))
        .padding(.horizontal, DS.Layout.screenMargin)
        .padding(.vertical, DS.Spacing.small)
    }

    private var isSendDisabled: Bool {
        !isSending && Self.isSendDisabled(input: model.chatDrafts[entry.id], isSending: false)
    }

    static func isSendDisabled(input: String, isSending: Bool) -> Bool {
        input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSending
    }

    /// Runs again when a turn asked before the sheet was closed and reopened lands in the entry.
    private func rebuildSession() async {
        var history = transcript.chatHistory ?? []
        if let session {
            let held = await session.history
            history = Self.merged(history, adding: held)
            guard history.count > held.count, !Task.isCancelled else { return }
            displayedHistory = history
            // The question being answered keeps its session; its save brings this back.
            guard !isSending else { return }
        }
        displayedHistory = history
        // On a device that will never have a model, a chat that came with its transcript is there to read.
        guard model.intelligence.isOffered else { return }
        sessionError = nil
        do {
            let s = try await TranscriptChat.makeSession(
                transcript: transcript,
                history: history,
                provider: .onDevice,
                digest: { [summaries = model.summaries, id = entry.id] in try await summaries.digest(for: id) }
            )
            guard !Task.isCancelled else { return }
            session = s
            displayedHistory = history
        } catch {
            guard !Task.isCancelled, session == nil else { return }
            sessionError = FailureText.cardMessage(for: error)
        }
    }

    /// Adds a session's turns to the ones the entry has by now, which can include some the session never saw.
    static func keep(turns: [ChatMessage], for entryID: LibraryEntry.ID, library: LibraryStore) async throws -> Transcript {
        try await library.mutateTranscript(for: entryID, reindex: false) { transcript in
            transcript.chatHistory = merged(transcript.chatHistory ?? [], adding: turns)
            transcript.clearStaleAfterTrim(.chat)
        }
    }

    nonisolated static func merged(_ stored: [ChatMessage], adding turns: [ChatMessage]) -> [ChatMessage] {
        let known = Set(stored.map(\.id))
        return stored + turns.filter { !known.contains($0.id) }
    }

    private func send(_ prompt: String? = nil) {
        let text = (prompt ?? model.chatDrafts[entry.id]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let session, !isSending else { return }
        if prompt == nil { model.chatDrafts[entry.id] = "" }
        turnError = nil
        let question = ChatMessage(role: .user, text: text)
        if let smallTalk = SmallTalk(text) {
            Task { await keep([question, ChatMessage(role: .assistant, text: Self.words(for: smallTalk))]) }
            return
        }
        asked = question
        answering = Task {
            var failure: (any Error)?
            do {
                for try await event in session.stream(text, id: question.id) {
                    if case .delta(let words) = event { reply += words }
                }
            } catch {
                failure = error
            }
            let words = ChatBubble.displayText(reply)
            var turns: [ChatMessage] = []
            if Task.isCancelled, !words.isEmpty {
                turns = await session.keepStopped(question: question, reply: ChatMessage(role: .assistant, text: words))
            } else if failure == nil, !Task.isCancelled {
                turns = await session.history
            } else {
                if let failure, !Task.isCancelled { turnError = FailureText.cardMessage(for: failure) }
                if prompt == nil { model.chatDrafts.giveBack(text, for: entry.id) }
            }
            asked = nil
            reply = ""
            if !turns.isEmpty { await keep(turns) }
        }
    }

    /// The model takes a greeting for a question, and answers it with a line of the transcript.
    static func words(for smallTalk: SmallTalk, bundle: Bundle = .main) -> String {
        switch smallTalk {
        case .greeting: String(localized: "Hello! What would you like to know about this recording?", bundle: bundle)
        case .thanks: String(localized: "You're welcome!", bundle: bundle)
        case .help: String(localized: "Ask anything about this recording. The answer comes from what was said in it.", bundle: bundle)
        }
    }

    /// In a task of its own, or a Stop would keep the turn from being saved.
    private func keep(_ turns: [ChatMessage]) async {
        displayedHistory = Self.merged(displayedHistory, adding: turns)
        await Task {
            do {
                onSave?(try await Self.keep(turns: turns, for: entry.id, library: model.library))
            } catch {
                model.lastError = FailureText.message(for: error)
            }
        }.value
    }
}

struct ChatBubble: View {
    let message: ChatMessage
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isUser = message.role == .user
        let blocks = isUser ? [] : ChatMarkdown.blocks(shown)
        let cutNote = message.cutOff == true ? FailureText.message(for: ReplyCutOff()) : nil
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            if shown.isEmpty {
                Text("No response")
                    .italic()
                    .foregroundStyle(.secondary)
            } else if isUser {
                Text(verbatim: shown)
                    .foregroundStyle(DS.Color.onAccent)
            } else {
                ReplyText(blocks: blocks, fillsWidth: false, isSelectable: false)
            }
            if let cutNote {
                Text(verbatim: cutNote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, DS.Spacing.regular)
        .padding(.vertical, 9)
        .background(isUser ? DS.Color.accentFill : Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.bubble, style: .continuous))
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: DS.Radius.bubble, style: .continuous))
        .contextMenu {
            if !shown.isEmpty {
                Button(action: copy) { Label("Copy", systemImage: "doc.on.doc") }
            }
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
        .padding(isUser ? .leading : .trailing, typeSize.isAccessibilitySize ? DS.Spacing.large : 88)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(spokenLabel(blocks, cutNote: cutNote))
        .accessibilityActions {
            if !shown.isEmpty { Button("Copy", action: copy) }
        }
    }

    /// The reply as it was written, Markdown marks included.
    private func copy() {
        UIPasteboard.general.string = shown
    }

    static var thinking: some View {
        Image(systemName: "ellipsis")
            .symbolEffect(.variableColor.iterative)
            .foregroundStyle(.secondary)
            .padding(.horizontal, DS.Spacing.regular)
            .padding(.vertical, 9)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: DS.Radius.bubble, style: .continuous))
            .accessibilityLabel(Text("Thinking…"))
    }

    private var shown: String { Self.displayText(message.text) }

    private func spokenLabel(_ blocks: [ChatMarkdown.Block], cutNote: String?) -> Text {
        if message.role == .user { return Text("\(String(localized: "You")): \(shown)") }
        let words = shown.isEmpty ? String(localized: "No response") : ChatMarkdown.spoken(blocks)
        return Text("\(String(localized: "Assistant")): \([words, cutNote].compactMap(\.self).joined(separator: "\n"))")
    }

    static func displayText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
