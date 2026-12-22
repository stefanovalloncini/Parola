import SwiftUI
import ParolaCore

struct LiveReplyBubble: View {
    let live: LiveReply
    let replyID: UUID
    let searchQuery: String

    var body: some View {
        let message = ChatMessage(id: replyID, role: .assistant, text: live.shown)
        if ChatSearch.matches(message, query: searchQuery) {
            ChatReplyText(blocks: live.display)
        }
    }
}
