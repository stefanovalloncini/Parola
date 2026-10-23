import SwiftUI

extension DS.Layout {
    /// `PageHeader` pads its own top by `regular`; this lifts its title to `pageTop` under the band.
    static let pageHeaderTop = pageTop - DS.Spacing.regular
    /// An inset List holds its first row this far under the toolbar by itself, so a title at the top of one takes that much less.
    static let pageTopInList = pageTop - DS.Library.listTopInset
    static let pageHeaderTopInList = pageHeaderTop - DS.Library.listTopInset
}

extension DS {
    enum Library {
        static let listTopInset: CGFloat = 10
        static let avatarSidebar: CGFloat = 20
        static let avatarPage: CGFloat = 40
        static let shortcutTileHeight: CGFloat = 66
        static let shortcutTileGlyph: CGFloat = 18
        static let shortcutCapsuleHeight: CGFloat = 28
        static let statTileMinimum: CGFloat = 144
        static let statTilePadding: CGFloat = 10
        static let modelBarWidth: CGFloat = 96
        static let modelRowHeight: CGFloat = 28
        static let expiryBarHeight: CGFloat = 2
    }
}

extension View {
    /// `PageHeader` pads its sides for a page; as the first row of a list, the list's own inset already does.
    func pageHeaderInListRow() -> some View {
        padding(.horizontal, -DS.Spacing.large)
    }
}
