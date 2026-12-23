import SwiftUI

/// The page's name and count in the toolbar's centre once the big title has scrolled off; it fades with the title's return.
struct CompactPageTitle: View {
    let title: String
    var count: Int?
    /// A binding, so the scroll threshold invalidates this leaf and not the page that owns the flag.
    @Binding var isShown: Bool
    /// True under search results, where the browse list is covered and its title would read over them.
    let hidden: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func isVisible(shown: Bool, hidden: Bool) -> Bool { shown && !hidden }

    private var visible: Bool { Self.isVisible(shown: isShown, hidden: hidden) }

    private var label: String {
        count.map { "\(title) · \(AppFormat.integer($0))" } ?? title
    }

    var body: some View {
        Text(verbatim: label)
            .font(DS.Font.heading)
            .foregroundStyle(DS.Color.primaryText)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: 260)
            .opacity(visible ? 1 : 0)
            .animation(reduceMotion ? nil : DS.Motion.route, value: visible)
            .accessibilityHidden(true, isEnabled: !visible)
    }
}
