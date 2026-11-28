import SwiftUI

/// The room a row keeps on its title line for its hover action, reserved so the columns beside it never move.
enum RowActionSlot {
    static let width: CGFloat = 28
    static let height: CGFloat = 20
}

/// What fills the slot: a glyph in a capsule, on the accent wash where the row is chosen on the accent.
struct RowActionGlyph: View {
    let systemImage: String
    var onAccent = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(onAccent ? DS.Color.onAccent : DS.Color.primaryText)
            .frame(width: RowActionSlot.width, height: RowActionSlot.height)
            .background(Capsule().fill(onAccent ? DS.Color.onAccentWash : DS.Palette.pillFill))
    }
}
