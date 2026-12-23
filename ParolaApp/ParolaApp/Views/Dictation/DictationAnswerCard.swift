import SwiftUI
import ParolaCore

/// A question asked by voice on the dictation pill: the question in one quiet line, then its answer as it is written.
struct DictationAnswerCard: View {
    let question: SpokenQuestionController
    @State private var copied = false

    private var style: MarkdownStyle {
        var style = MarkdownStyle.body
        style.isSelectable = false
        return style
    }

    var body: some View {
        if let card = question.card {
            VStack(alignment: .leading, spacing: 0) {
                asked(card)
                VStack(alignment: .leading, spacing: DS.Spacing.small) { answer(card) }
                    .padding(.top, DS.Spacing.tight)
                // They come once there is something to do with the answer, which also says it is finished.
                if card.ending != nil {
                    buttons(card)
                        .padding(.top, DS.Spacing.regular)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { copied = false }
            }
        }
    }

    private func asked(_ card: SpokenQuestionController.Card) -> some View {
        HStack(spacing: DS.Spacing.snug) {
            if let isAboutSelection = card.isAboutSelection {
                let subject: LocalizedStringKey = isAboutSelection ? "Selected Text" : "Whole Library"
                Text(subject)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .fixedSize()
            }
            Text(verbatim: card.question)
                .fontWeight(.regular)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(Text(verbatim: card.question))
            Spacer(minLength: DS.Spacing.small)
            Button { question.end() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(GlyphButtonStyle(side: DS.Floating.control, form: .circle))
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
            .axLeaf("HUD.Button.CloseAnswer")
        }
        .font(DS.Font.caption)
        .foregroundStyle(.secondary)
        // The × sits in the corner's curve, and its height doesn't push the words down.
        .padding([.top, .trailing], -DS.Spacing.tight)
    }

    @ViewBuilder
    private func answer(_ card: SpokenQuestionController.Card) -> some View {
        switch card.ending {
        case .failed(let message, _)?:
            HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DS.Color.warningText)
                    .accessibilityHidden(true)
                Text(verbatim: message)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(DS.Font.body)
        case .nothing(let message)?:
            Text(verbatim: message)
                .font(DS.Font.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        case .answered?, nil:
            let excerpt = SpokenAnswerExcerpt(question.words)
            if excerpt.text.isEmpty {
                HStack(spacing: DS.Spacing.small) {
                    ChatThinkingIndicator(isActive: true)
                        .fixedSize()
                        .accessibilityLabel("Answering")
                    if card.isQueued {
                        Text("Queued")
                            .font(DS.Font.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                // A line of the answer's own height, so the first words come in where the dots were.
                .frame(height: 16)
            } else {
                MarkdownView(blocks: ChatMarkdown.blocks(excerpt.text), style: style)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if excerpt.goesOn {
                    Text("The answer goes on in Ask Library.")
                        .font(DS.Font.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Closer together where a language's words are long.
    private func buttons(_ card: SpokenQuestionController.Card) -> some View {
        ViewThatFits(in: .horizontal) {
            buttons(card, spacing: DS.Spacing.medium)
            buttons(card, spacing: DS.Spacing.regular)
        }
    }

    private func buttons(_ card: SpokenQuestionController.Card, spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            switch card.ending {
            case .failed(_, let canTryAgain)?:
                if canTryAgain {
                    button("Try Again", help: "Asks the question again", id: "HUD.Button.AskAgain") { question.tryAgain() }
                }
                openAskLibrary
            case .nothing?:
                openAskLibrary
            case .answered?, nil:
                button(
                    question.replaces ? "Replace" : "Insert",
                    help: question.replaces ? "Puts the answer in place of the selected text" : "Puts the answer where the cursor is",
                    id: "HUD.Button.InsertAnswer"
                ) { question.insert() }
                button(copied ? "Copied" : "Copy", help: "Copy Answer", id: "HUD.Button.CopyAnswer") {
                    question.copy()
                    copied = true
                }
                // Ask Library never sees the selected text, so there is no asking more about it there.
                button(
                    card.isAboutSelection == true ? "Open Ask Library" : "Ask More",
                    help: "Opens Ask Library with this question and its answer", id: "HUD.Button.AskMore"
                ) { question.askMore() }
            }
        }
    }

    private var openAskLibrary: some View {
        button("Open Ask Library", help: "Opens Ask Library with this question", id: "HUD.Button.OpenAskLibrary") { question.askMore() }
    }

    private func button(_ title: LocalizedStringKey, help: LocalizedStringKey, id: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.quiet)
            .lineLimit(1)
            .font(DS.Font.caption.weight(.semibold))
            .foregroundStyle(DS.Color.accentInk)
            .help(help)
            .axLeaf(id)
    }
}
