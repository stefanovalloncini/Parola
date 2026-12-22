import SwiftUI
import ParolaCore

enum ChatSearch {
    static func matches(_ message: ChatMessage, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        return message.text.range(of: trimmed, options: .caseInsensitive) != nil
    }
}

private enum ChatAnchor {
    static let top = "top"
    static let thinking = "thinking"
    static let failure = "failure"
}

/// The conversation as a page: the title block, the tool row pinned under the toolbar, then the turns.
struct ChatMessageList<Tools: View>: View {
    let history: [ChatMessage]
    /// The reply on its way; nil while none is.
    let live: LiveReply?
    let searchQuery: String
    let isSearching: Bool
    let isSending: Bool
    var failure: AIFailure?
    /// Shown under the dots while the reply waits for the model to finish another task.
    var waitingNote: String?
    @ViewBuilder let tools: Tools

    @Environment(\.transcriptTextStep) private var textStep
    @State private var columnWidth: CGFloat = 0

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    TranscriptTitleHeading(gapBelow: DS.Spacing.regular)
                        .id(ChatAnchor.top)
                    Section {
                        turns
                    } header: {
                        tools
                            .background(DS.Palette.page)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columnWidth = $0 }
                .readingColumnFrame(textStep)
                .padding(.bottom, DS.Spacing.regular)
            }
            .headerBandSource()
            .onChange(of: history.count) { _, _ in
                scrollToEnd(proxy: proxy)
            }
            .onAppear {
                if live != nil { scrollToEnd(proxy: proxy) }
            }
            .onChange(of: live?.replyID) { _, replyID in
                if replyID != nil { scrollToEnd(proxy: proxy) }
            }
            .onChange(of: isSending) { _, sending in
                if sending { scrollToEnd(proxy: proxy) }
            }
            .onChange(of: isSearching) { _, searching in
                if searching { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(ChatAnchor.top, anchor: .top) } }
            }
            .onChange(of: failure) { _, failure in
                guard failure != nil else { return }
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(ChatAnchor.failure, anchor: .bottom) }
            }
        }
    }

    @ViewBuilder
    private var turns: some View {
        let visible = history.filter { ChatSearch.matches($0, query: searchQuery) }
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if visible.isEmpty && live?.replyID == nil && !trimmedQuery.isEmpty {
            ContentUnavailableView.search(text: trimmedQuery)
                .padding(.top, DS.Spacing.xlarge)
        }
        ForEach(visible) { message in
            ChatBubble(message: message, maxUserWidth: userBubbleWidth)
                .id(message.id)
                .padding(.top, DS.Layout.turnGap)
        }
        if let live, let replyID = live.replyID {
            LiveReplyBubble(live: live, replyID: replyID, searchQuery: searchQuery)
                .id(replyID)
                .padding(.top, DS.Layout.turnGap)
        }
        if isSending {
            VStack(alignment: .leading, spacing: DS.Spacing.small) {
                ChatThinkingIndicator(isActive: isSending)
                if let waitingNote {
                    Text(verbatim: waitingNote)
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .axLeaf("Chat.Label.WaitingForModel")
                }
            }
            .id(ChatAnchor.thinking)
            .padding(.top, DS.Layout.turnGap)
        } else if let failure {
            ChatTurnFailure(failure: failure)
                .id(ChatAnchor.failure)
                .padding(.top, DS.Layout.turnGap)
        }
    }

    private var userBubbleWidth: CGFloat {
        columnWidth > 0 ? columnWidth * 0.75 : .infinity
    }

    private func scrollToEnd(proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) {
            if isSending {
                proxy.scrollTo(ChatAnchor.thinking, anchor: .bottom)
            } else if let replyID = live?.replyID {
                proxy.scrollTo(replyID, anchor: .bottom)
            } else if let last = history.last {
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
    }
}
