import SwiftUI
import ParolaCore

struct ChatBubble: View {
    let message: ChatMessage
    var maxUserWidth: CGFloat = .infinity

    var body: some View {
        if message.role == .user {
            userBubble
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(String(localized: "You")): \(shown)")
        } else {
            FinishedReply(text: shown, wasCutOff: message.cutOff == true)
        }
    }

    private var shown: String { Self.displayText(message.text) }

    private var userBubble: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            Text(verbatim: shown)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.onAccent)
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, DS.Spacing.regular)
                .padding(.vertical, DS.Spacing.small)
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.bubble, style: .continuous)
                        .fill(DS.Color.accentFill)
                )
                .frame(maxWidth: maxUserWidth, alignment: .trailing)
        }
    }

    static func displayText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Apart from the bubble, so resizing the window, which changes only the bubble's width, doesn't read the Markdown again.
private struct FinishedReply: View {
    let text: String
    let wasCutOff: Bool
    @Environment(\.transcriptTextStep) private var textStep
    @Environment(\.serifTranscript) private var serif

    var body: some View {
        let blocks = ChatMarkdown.blocks(text)
        let cutNote = wasCutOff ? FailureText.message(for: ReplyCutOff()) : nil
        let words = text.isEmpty ? String(localized: "No response") : ChatMarkdown.spoken(blocks)
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            if text.isEmpty {
                Text("No response")
                    .font(DS.Font.transcript(step: ChatReplyText.step(textStep), serif: serif))
                    .italic()
                    .foregroundStyle(DS.Color.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ChatReplyText(blocks: blocks)
            }
            if let cutNote {
                Text(verbatim: cutNote)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .axLeaf("Chat.Label.ReplyCutOff")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(String(localized: "Assistant")): \([words, cutNote].compactMap(\.self).joined(separator: "\n"))")
    }
}

/// An assistant's words on the page: no bubble, the reading face one step down, the full column.
struct ChatReplyText: View {
    let blocks: [ChatMarkdown.Block]
    @Environment(\.transcriptTextStep) private var textStep
    @Environment(\.serifTranscript) private var serif

    static func step(_ page: TranscriptTextStep) -> TranscriptTextStep { TranscriptTextStep(page.value - 1) }

    var body: some View {
        MarkdownView(blocks: blocks, style: .reading(Self.step(textStep), serif: serif))
            .foregroundStyle(DS.Color.primaryText)
    }
}
