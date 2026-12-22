import SwiftUI

struct InlineEmptyText: View {
    let text: LocalizedStringKey
    /// What people put in the list, for a list that is empty because nothing was added yet.
    let example: LocalizedStringKey?

    init(_ text: LocalizedStringKey, example: LocalizedStringKey? = nil) {
        self.text = text
        self.example = example
    }

    var body: some View {
        VStack(spacing: DS.Spacing.tight) {
            Text(text)
                .font(DS.Font.body)
                .foregroundStyle(example == nil ? DS.Color.secondaryText : DS.Color.primaryText)
            if let example {
                Text(example)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, DS.Spacing.regular)
    }
}
