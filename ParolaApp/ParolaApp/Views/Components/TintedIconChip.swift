import SwiftUI

/// A glyph in a rounded square washed with its own tint: engines, features, permissions.
struct TintedIconChip: View {
    let symbol: String
    let tint: Color
    var side: CGFloat = 32

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DS.Radius.forTile(side: side), style: .continuous)
                .fill(tint.opacity(0.15))
            Image(systemName: symbol)
                .font(DS.Font.heading)
                .foregroundStyle(tint)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}
