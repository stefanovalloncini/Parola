import SwiftUI
import ParolaCore

/// The shortcut tiles pinned under the sidebar's list. It reads only the shortcut store, so resizing or editing them never redraws the places above.
struct SidebarShortcuts: View {
    @Environment(AppModel.self) private var model
    let windowIsShort: Bool

    nonisolated static let tileHeight: CGFloat = DS.Library.shortcutTileHeight
    nonisolated static let columns = 2
    nonisolated static let maxRows = 3
    /// Under this sidebar height the list above the tiles gets down to about three rows, so the section starts closed.
    nonisolated static let shortHeight: CGFloat = 640

    /// Up to three rows of two; past that the last tile is More and holds the rest.
    nonisolated static func split(count: Int) -> (shown: Int, folded: Int) {
        let capacity = columns * maxRows
        guard count > capacity else { return (count, 0) }
        return (capacity - 1, count - (capacity - 1))
    }

    var body: some View {
        let store = model.shortcuts
        Group {
            if store.showsInSidebar {
                section(store)
            }
        }
    }

    private func section(_ store: ShortcutStore) -> some View {
        let items = store.items
        let collapsed = ShortcutStore.isCollapsed(choice: store.collapsedChoice, windowIsShort: windowIsShort)
        return VStack(alignment: .leading, spacing: DS.Spacing.small) {
            header(store, collapsed: collapsed)
            if !collapsed {
                grid(items)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, DS.Spacing.small)
        .padding(.bottom, DS.Spacing.regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .top) {
            Divider().opacity(0.6)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shortcuts")
        .axLeaf("Shortcuts")
    }

    private func header(_ store: ShortcutStore, collapsed: Bool) -> some View {
        HStack(spacing: DS.Spacing.tight) {
            Button {
                store.setCollapsed(!collapsed)
            } label: {
                HStack(spacing: DS.Spacing.tight) {
                    Text("Shortcuts")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.Color.secondaryText)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(DS.Color.secondaryText)
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(QuietButtonStyle(reach: CGSize(width: 4, height: 2)))
            .accessibilityLabel("Shortcuts")
            .accessibilityValue(collapsed ? Text("Collapsed") : Text("Expanded"))
            .help(collapsed ? "Show Shortcuts" : "Hide Shortcuts")
            .axLeaf("Shortcuts.Disclosure")
            Spacer(minLength: 0)
            ShortcutAddMenu {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DS.Color.secondaryText)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, DS.Spacing.tight)
    }

    private func grid(_ items: [LibraryShortcut]) -> some View {
        let parts = Self.split(count: items.count)
        let columns = Array(repeating: GridItem(.flexible(), spacing: DS.Spacing.small), count: Self.columns)
        return LazyVGrid(columns: columns, spacing: DS.Spacing.small) {
            ForEach(items.prefix(parts.shown)) { shortcut in
                SidebarShortcutTile(shortcut: shortcut)
            }
            if parts.folded > 0 {
                SidebarMoreTile(folded: Array(items.dropFirst(parts.shown)))
            }
        }
        .focusSection()
    }
}

private struct SidebarShortcutTile: View {
    let shortcut: LibraryShortcut
    @Environment(AppModel.self) private var model

    var body: some View {
        let name = shortcut.displayName(in: model)
        let title = shortcut.tileTitle(appName: name)
        let help = shortcut.help(appName: name)
        Button { model.run(shortcut) } label: {
            SidebarTileLabel(title: title) {
                ShortcutGlyph(shortcut: shortcut, side: DS.Library.shortcutTileGlyph, chip: true)
            }
        }
        .buttonStyle(SidebarTileStyle())
        .disabled(!model.isAvailable(shortcut))
        .help(help)
        .contextMenu { ShortcutContextMenu(shortcut: shortcut, place: .sidebar) }
        .shortcutAccessibility(shortcut, title: title, help: help, place: .sidebar, model: model)
        .axLeaf("Shortcut.\(shortcut.id)")
    }
}

private struct SidebarMoreTile: View {
    let folded: [LibraryShortcut]

    var body: some View {
        Menu {
            ForEach(folded) { shortcut in
                FoldedShortcutItem(shortcut: shortcut)
            }
        } label: {
            SidebarTileLabel(title: String(localized: "More…")) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(DS.Color.secondaryText)
                    .frame(width: DS.Library.shortcutTileGlyph, height: DS.Library.shortcutTileGlyph)
                    .background(RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous).fill(DS.Palette.pillFillHover))
            }
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(SidebarTileStyle())
        .help("More Shortcuts")
        .accessibilityLabel("More Shortcuts")
        .axLeaf("Shortcuts.More")
    }
}

private struct SidebarTileLabel<Glyph: View>: View {
    let title: String
    @ViewBuilder let glyph: Glyph
    @Environment(\.controlActiveState) private var controlActiveState

    private var isKey: Bool { controlActiveState == .key }

    /// The label sits under the glyph, so two lines fit between them and the tile's foot (8 + 18 + 4 + 28 + 8 = 66) and first lines line up across a row in Italian. The narrow trailing side leaves "transkribieren" its line at the sidebar's least width.
    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            glyph
                .opacity(isKey ? 1 : 0.55)
            Text(verbatim: title)
                .font(DS.Font.secondary.weight(.medium))
                .foregroundStyle(isKey ? DS.Color.primaryText : DS.Color.secondaryText)
                .lineLimit(2)
                .allowsTightening(true)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding([.vertical, .leading], DS.Spacing.small)
        .padding(.trailing, DS.Spacing.tight)
        .frame(maxWidth: .infinity, minHeight: SidebarShortcuts.tileHeight, maxHeight: SidebarShortcuts.tileHeight, alignment: .leading)
    }
}

private struct SidebarTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration)
    }

    private struct Chrome: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorSchemeContrast) private var contrast
        @State private var hovering = false

        private var fill: Color {
            if configuration.isPressed { return DS.Palette.pillFillHover }
            return hovering && isEnabled ? DS.Palette.pillFill : DS.Palette.subtleFill
        }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: DS.Radius.regular, style: .continuous)
            configuration.label
                .background(shape.fill(fill))
                .overlay {
                    if contrast == .increased {
                        shape.strokeBorder(DS.Palette.divider, lineWidth: 0.5)
                    }
                }
                .contentShape(shape)
                .opacity(isEnabled ? 1 : DS.Opacity.disabled)
                .onHover { hovering = $0 }
        }
    }
}

/// The sidebar's list with the tiles under it; the short-window flag lives here, so crossing it redraws the tiles and not the list's own pass.
struct SidebarShortcutsHost<Content: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder let content: Content
    @State private var windowIsShort = false

    var body: some View {
        VStack(spacing: 0) {
            content
            SidebarShortcuts(windowIsShort: windowIsShort)
                .axBranch("Sidebar")
        }
        .onGeometryChange(for: Bool.self) { $0.size.height < SidebarShortcuts.shortHeight } action: { windowIsShort = $0 }
        .task { await model.shortcuts.refreshMeetingApps() }
    }
}
