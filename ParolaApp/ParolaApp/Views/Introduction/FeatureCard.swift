import SwiftUI

/// One feature in the grid: what it is on the left, a looping sketch of it on the right.
struct FeatureCard: View {
    let item: FeatureRow.Item
    let hotkeyName: String

    var body: some View {
        HStack(alignment: .top, spacing: DS.Spacing.regular) {
            FeatureRow(item: item)
                .frame(maxWidth: .infinity, alignment: .leading)
            FeatureVignette(kind: item.kind, hotkeyName: hotkeyName)
        }
        .padding(DS.Spacing.medium)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .introCard()
    }
}
