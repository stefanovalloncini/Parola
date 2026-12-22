import SwiftUI
import ParolaCore

struct ChatBubble: View {
    let message: ChatMessage
    var maxUserWidth: CGFloat = .infinity

    var body: some View {
        Group {
            if message.role == .user {
                userBubble
            } else {
                VStack(alignment: .leading, spacing: DS.Spacing.small) {
                    ChatReplyText(text: shown.isEmpty ? nil : ChatMarkdown.attributed(shown))
                    if let cutNote {
                        Text(verbatim: cutNote)
                            .font(DS.Font.secondary)
                            .foregroundStyle(DS.Color.secondaryText)
                            .axLeaf("Chat.Label.ReplyCutOff")
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(message.role == .user ? String(localized: "You") : String(localized: "Assistant")): \(shown.isEmpty ? String(localized: "No response") : message.text)\(cutNote.map { "\n" + $0 } ?? "")")
    }

    private var shown: String { Self.displayText(message.text) }
    private var cutNote: String? { message.cutOff == true ? FailureText.message(for: ReplyCutOff()) : nil }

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

/// An assistant's words on the page: no bubble, the reading face one step down, the full column.
struct ChatReplyText: View {
    let text: AttributedString?
    @Environment(\.transcriptTextStep) private var textStep
    @Environment(\.serifTranscript) private var serif

    var body: some View {
        let step = TranscriptTextStep(textStep.value - 1)
        Group {
            if let text {
                Text(text)
                    .font(DS.Font.transcript(step: step, serif: serif))
                    .foregroundStyle(DS.Color.primaryText)
                    .lineSpacing(step.leading)
                    .textSelection(.enabled)
            } else {
                Text("No response")
                    .font(DS.Font.transcript(step: step, serif: serif))
                    .italic()
                    .foregroundStyle(DS.Color.secondaryText)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
