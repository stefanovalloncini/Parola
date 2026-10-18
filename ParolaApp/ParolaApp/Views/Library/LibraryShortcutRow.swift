import SwiftUI
import ParolaCore

/// The row of shortcut buttons under the Library page's header. It reads only the shortcut store, so the list above and below it never redraws for it.
struct LibraryShortcutRow: View {
    @Environment(AppModel.self) private var model
    @State private var measuredWidths: [String: CGFloat] = [:]
    @State private var visibleCount = Int.max

    nonisolated static let spacing: CGFloat = 8
    nonisolated static let height: CGFloat = 34
    nonisolated static let trailingButtonWidth: CGFloat = 34

    /// How many tiles fit before the rest fold into More; every tile shows when the row is wide enough for them all and the plus.
    nonisolated static func fittingCount(tileWidths: [CGFloat], available: CGFloat) -> Int {
        guard available > 0, !tileWidths.isEmpty else { return tileWidths.count }
        let unit = trailingButtonWidth + spacing
        var used: CGFloat = 0
        var fitting = 0
        for (index, width) in tileWidths.enumerated() {
            used += width + spacing
            let reserve = unit + (index + 1 < tileWidths.count ? unit : 0)
            if used + reserve - spacing > available { break }
            fitting = index + 1
        }
        return fitting
    }

    var body: some View {
        let store = model.shortcuts
        let items = store.items
        let sidebarVisible = model.mainSidebar.visibility != .detailOnly
        ZStack {
            if store.showsOnLibraryPage(sidebarVisible: sidebarVisible) {
                row(items)
                    .padding(.top, DS.Spacing.regular)
            }
        }
        .task { await store.refreshMeetingApps() }
    }

    private func row(_ items: [LibraryShortcut]) -> some View {
        let widths = items.map { measuredWidths[$0.id] ?? 0 }
        let shown = min(visibleCount, items.count)
        return HStack(spacing: Self.spacing) {
            ForEach(items.prefix(shown)) { shortcut in
                ShortcutButton(shortcut: shortcut, place: .libraryPage)
            }
            if shown < items.count {
                moreMenu(Array(items.dropFirst(shown)))
            }
            ShortcutAddMenu {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DS.Color.secondaryText)
                    .frame(width: Self.trailingButtonWidth, height: Self.height)
                    .contentShape(Rectangle())
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.height)
        .background {
            Color.clear
                .id(widths)
                .onGeometryChange(for: Int.self) {
                    Self.fittingCount(tileWidths: widths, available: $0.size.width)
                } action: { visibleCount = $0 }
        }
        .background(alignment: .leading) { measuringCopy(items) }
        .axBranch("Shortcuts")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shortcuts")
        .axLeaf("Shortcuts")
    }

    /// An unfolded copy nobody sees or reaches, so the row knows each tile's width before it would overflow.
    private func measuringCopy(_ items: [LibraryShortcut]) -> some View {
        HStack(spacing: Self.spacing) {
            ForEach(items) { shortcut in
                ShortcutButton(shortcut: shortcut, place: .libraryPage)
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measuredWidths[shortcut.id] = $0 }
            }
        }
        .fixedSize()
        .hidden()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func moreMenu(_ folded: [LibraryShortcut]) -> some View {
        Menu {
            ForEach(folded) { shortcut in
                FoldedShortcutItem(shortcut: shortcut)
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(DS.Color.secondaryText)
                .frame(width: Self.trailingButtonWidth, height: Self.height)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .help("More Shortcuts")
        .accessibilityLabel("More Shortcuts")
        .axLeaf("More")
    }
}

/// One folded shortcut in the More menu, by name.
struct FoldedShortcutItem: View {
    let shortcut: LibraryShortcut
    @Environment(AppModel.self) private var model

    var body: some View {
        let title = shortcut.title(appName: shortcut.displayName(in: model))
        Button { model.run(shortcut) } label: {
            Label(title, systemImage: shortcut.systemImage)
        }
        .disabled(!model.isAvailable(shortcut))
        .labelStyle(.titleAndIcon)
    }
}

/// A compact tile: a hairline edge, no shadow, the shortcut's icon and name.
struct ShortcutButton: View {
    let shortcut: LibraryShortcut
    let place: ShortcutPlace
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.shortcuts
        let name = shortcut.displayName(in: model)
        let title = shortcut.tileTitle(appName: name)
        let help = shortcut.help(appName: name)
        Button { model.run(shortcut) } label: {
            HStack(spacing: DS.Spacing.snug) {
                ShortcutGlyph(shortcut: shortcut, side: 18)
                Text(verbatim: title)
                    .font(DS.Font.bodyStrong)
                    .foregroundStyle(DS.Color.primaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: LibraryShortcutRow.height)
        }
        .buttonStyle(ShortcutTileStyle())
        .disabled(!model.isAvailable(shortcut))
        .help(help)
        .contextMenu { ShortcutContextMenu(shortcut: shortcut, place: place) }
        .shortcutAccessibility(shortcut, title: title, help: help, store: store)
        .axLeaf("Shortcut.\(shortcut.id)")
    }
}

struct ShortcutTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration)
    }

    private struct Chrome: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(hovering && isEnabled ? DS.Palette.surfaceHover : .clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(DS.Color.separator, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : DS.Opacity.disabled)
                .onHover { hovering = $0 }
        }
    }
}
