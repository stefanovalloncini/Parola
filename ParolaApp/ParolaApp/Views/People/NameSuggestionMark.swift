import SwiftUI
import ParolaCore

/// The quiet lines under an unnamed speaker whose name the conversation may give away: the name, its line, Use and Dismiss.
struct NameSuggestionMark: View {
    static let symbol = "quote.bubble"

    let suggestion: SpeakerNameSuggestion
    let leafPrefix: String

    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.hair) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Spacing.regular) {
                    mark
                    answers
                }
                VStack(alignment: .leading, spacing: DS.Spacing.tight) {
                    mark
                    answers
                }
            }
            Text(Self.quoted(suggestion.quote))
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .help(Self.quoted(suggestion.quote))
                // Read as the mark's value.
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
    }

    static func quoted(_ quote: String) -> String {
        String(localized: "“\(quote)”")
    }

    private var items: [MenuActionItem] {
        let suggester = model.peopleController.nameSuggester
        let suggestion = suggestion
        return [
            MenuActionItem(id: "useName", title: Text("Use"), symbol: "checkmark", leaf: "\(leafPrefix).UseSuggestedName") {
                Task { await suggester.use(suggestion) }
            },
            MenuActionItem(id: "dismissName", title: Text("NameSuggestion.Dismiss"), symbol: "xmark", leaf: "\(leafPrefix).DismissSuggestedName") {
                suggester.dismiss(suggestion)
            },
        ]
    }

    private var mark: some View {
        Label {
            Text("Might be \(suggestion.name)")
        } icon: {
            Image(systemName: Self.symbol)
        }
        .font(DS.Font.secondary)
        .foregroundStyle(DS.Color.secondaryText)
        .lineLimit(1)
        .help(Self.quoted(suggestion.quote))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Might be \(suggestion.name)"))
        .accessibilityValue(Text(verbatim: Self.quoted(suggestion.quote)))
        .menuAccessibility([items])
    }

    private var answers: some View {
        HStack(spacing: DS.Spacing.regular) {
            ForEach(items) { item in
                Button(action: item.perform) {
                    item.title
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.accentInk)
                }
                .buttonStyle(.quiet)
                .fixedSize()
                .axLeaf(item.leaf)
            }
        }
    }
}
