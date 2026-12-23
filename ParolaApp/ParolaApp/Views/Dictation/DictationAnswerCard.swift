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
            VStack(alignment: .leading, spacing: DS.Spacing.small) {
                asked(card)
                answer(card)
                buttons(card)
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
        let subject: LocalizedStringKey = card.selection == nil ? "Asked about your library" : "Asked about the text you selected"
        let isAsked = card.turnID != nil || card.ending != nil
        return HStack(spacing: DS.Spacing.snug) {
            Image(systemName: card.selection == nil ? "books.vertical" : "text.quote")
                .help(subject)
                .accessibilityLabel(subject)
                .opacity(isAsked ? 1 : 0)
                .accessibilityHidden(!isAsked)
            Text(verbatim: card.question)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(Text(verbatim: card.question))
            Spacer(minLength: DS.Spacing.small)
            Button { question.end() } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(GlyphButtonStyle(side: DS.Floating.control, form: .circle))
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
            .axLeaf("HUD.Button.CloseAnswer")
        }
        .font(DS.Font.caption)
        .foregroundStyle(.secondary)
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
                ChatThinkingIndicator(isActive: true)
                    .accessibilityLabel("Answering")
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

    private func buttons(_ card: SpokenQuestionController.Card) -> some View {
        HStack(spacing: DS.Spacing.medium) {
            switch card.ending {
            case .failed(_, let canTryAgain)?:
                if canTryAgain {
                    button("Try Again", help: "Asks the question again", id: "HUD.Button.AskAgain") { question.tryAgain() }
                }
                openAskLibrary
            case .nothing?:
                openAskLibrary
            case .answered?, nil:
                Group {
                    button("Insert", help: "Puts the answer where the cursor is, in place of any selected text", id: "HUD.Button.InsertAnswer") {
                        question.insert()
                    }
                    button(copied ? "Copied" : "Copy", help: "Copy Answer", id: "HUD.Button.CopyAnswer") {
                        question.copy()
                        copied = true
                    }
                }
                .disabled(card.ending == nil)
                button("Ask More", help: "Opens Ask Library with this question and its answer", id: "HUD.Button.AskMore") { question.askMore() }
                    .disabled(card.turnID == nil)
            }
        }
    }

    private var openAskLibrary: some View {
        button("Open Ask Library", help: "Opens Ask Library with this question", id: "HUD.Button.OpenAskLibrary") { question.askMore() }
    }

    private func button(_ title: LocalizedStringKey, help: LocalizedStringKey, id: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.quiet)
            .font(DS.Font.caption.weight(.semibold))
            .foregroundStyle(DS.Color.accentInk)
            .help(help)
            .axLeaf(id)
    }
}
