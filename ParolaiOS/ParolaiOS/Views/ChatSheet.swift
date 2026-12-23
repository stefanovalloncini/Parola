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
    @State private var isSending: Bool = false
    @State private var displayedHistory: [ChatMessage] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack {
            Group {
                if let error = sessionError {
                    ContentUnavailableView(
                        "Chat unavailable",
                        systemImage: "exclamationmark.bubble",
                        description: Text(error)
                    )
                } else if session == nil {
                    ProgressView()
                } else {
                    messages
                        .safeAreaBar(edge: .bottom) { composer }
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
    }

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
                        if isSending {
                            ChatBubble.thinking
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

    private var composer: some View {
        @Bindable var drafts = model.chatDrafts
        return HStack(alignment: .bottom, spacing: DS.Spacing.small) {
            TextField("Ask about this transcript…", text: $drafts[entry.id], axis: .vertical)
                .lineLimit(1...5)
                .submitLabel(.send)
                .onSubmit { send() }
            Button { send() } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(isSendDisabled ? Color.secondary : DS.Color.onAccent)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(isSendDisabled ? Color(.tertiarySystemFill) : DS.Color.accentFill))
            }
            .accessibilityLabel(Text("Send"))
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
        Self.isSendDisabled(input: model.chatDrafts[entry.id], isSending: isSending)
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
        sessionError = nil
        do {
            let s = try await TranscriptChat.makeSession(
                transcript: transcript,
                history: history,
                provider: .onDevice,
                digest: keptDigest()
            )
            guard !Task.isCancelled else { return }
            session = s
            displayedHistory = history
        } catch {
            guard !Task.isCancelled, session == nil else { return }
            sessionError = FailureText.cardMessage(for: error)
        }
    }

    /// The summary a long chat is condensed around, written once and kept as the entry's summary.
    private func keptDigest() -> @Sendable () async throws -> Summary {
        let transcript = transcript
        let library = model.library
        let entryID = entry.id
        let refresh = onSave
        return { @MainActor in
            let written = try await SummaryService(budget: .onDevice).summarise(transcript)
            let saved = await Self.keep(digest: written, for: entryID, in: transcript, library: library)
            refresh?(saved)
            return saved.summary ?? written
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

    /// Saves a chat's digest as the entry's summary, leaving the chapters the entry already had.
    static func keep(digest written: Summary, for entryID: LibraryEntry.ID, in transcript: Transcript, library: LibraryStore) async -> Transcript {
        let chapters = transcript.chapters?.isEmpty == false ? transcript.chapters : written.chapters
        var kept = written
        kept.chapters = chapters ?? []
        try? await library.setSummary(kept, chapters: chapters, for: entryID)
        return (try? await library.load(entryID))?.document.transcript ?? transcript
    }

    private func send(_ prompt: String? = nil) {
        let text = (prompt ?? model.chatDrafts[entry.id]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let session, !isSending else { return }
        if prompt == nil { model.chatDrafts[entry.id] = "" }
        isSending = true
        turnError = nil
        Task {
            do {
                _ = try await session.ask(text)
                let updated = await session.history
                displayedHistory = Self.merged(displayedHistory, adding: updated)
                do {
                    let stored = try await Self.keep(turns: updated, for: entry.id, library: model.library)
                    onSave?(stored)
                } catch {
                    model.lastError = FailureText.message(for: error)
                }
                isSending = false
            } catch {
                turnError = FailureText.cardMessage(for: error)
                if prompt == nil { model.chatDrafts.giveBack(text, for: entry.id) }
                isSending = false
            }
        }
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
