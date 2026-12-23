import SwiftUI
import ParolaCore

enum FolderCardCopy {
    /// "12 transcripts · 3 h 4 min", or "Empty" for a folder with nothing in it or below it.
    static func stats(_ summary: LibraryFolderSummary?, bundle: Bundle = .main) -> String {
        guard let summary, let count = LibraryListContent.totalsLabel(for: summary.count, bundle: bundle) else {
            return String(localized: "Empty", bundle: bundle)
        }
        guard summary.seconds >= 1 else { return count }
        return "\(count) · \(AppFormat.duration(seconds: summary.seconds, bundle: bundle))"
    }

    static func lastChange(_ date: Date, bundle: Bundle = .main, locale: Locale = AppFormat.locale) -> String {
        let style = Date.RelativeFormatStyle(presentation: .named, locale: locale, capitalizationContext: .middleOfSentence)
        return String(localized: "Changed \(date.formatted(style))", bundle: bundle)
    }
}

enum FolderShelfRules {
    static let minimumCardWidth: CGFloat = 176

    static func columnCount(width: CGFloat) -> Int {
        max(1, Int((width + DS.Spacing.regular) / (minimumCardWidth + DS.Spacing.regular)))
    }
}

/// The Library's folder shelf, and a folder page's subfolders: one card per folder, as many columns as fit.
struct FolderShelf: View {
    let folders: [LibraryFolder]
    /// The Library shows one row until Show All; a folder page shows every subfolder.
    var foldsToOneRow = false

    /// No dot in the key: `@AppStorage` observes through KVO, which reads a dot as a key path.
    @AppStorage("libraryShowsAllFolders", store: DefaultsStore.current) private var showsAll = false
    /// Nil until the shelf is measured.
    @State private var columns: Int?

    private var folds: Bool { foldsToOneRow && columns.map { folders.count > $0 } == true }

    private var shown: [LibraryFolder] {
        foldsToOneRow && !showsAll ? Array(folders.prefix(columns ?? 1)) : folders
    }

    private var showAllButton: some View {
        let title = showsAll ? String(localized: "Show Fewer") : String(localized: "Show All")
        return Button { showsAll.toggle() } label: {
            Text(verbatim: title)
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
        }
        .buttonStyle(.quiet)
        .help(title)
        .accessibilityLabel(Text(verbatim: "\(String(localized: "Folders")): \(title)"))
        .axLeaf("Button.ShowAllFolders")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.regular) {
                SectionCaption("Folders")
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                if folds { showAllButton }
            }
            .padding(.top, DS.Spacing.large)
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: DS.Spacing.regular), count: columns ?? 1),
                alignment: .leading,
                spacing: DS.Spacing.regular
            ) {
                ForEach(shown) { folder in
                    FolderCard(folder: folder)
                }
            }
            .onGeometryChange(for: Int.self) { FolderShelfRules.columnCount(width: $0.size.width) } action: { columns = $0 }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Folders")
        .axBranch("FolderShelf")
    }
}

/// One folder as a card: its tile, name, what it holds and when that last changed. A drop files into it.
struct FolderCard: View {
    let folder: LibraryFolder

    @Environment(AppModel.self) private var model: AppModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var targeted = false

    var body: some View {
        let summary = model?.folderSummaries[folder.id]
        let stats = FolderCardCopy.stats(summary)
        let changed = summary?.lastChange.map { FolderCardCopy.lastChange($0) }
        Button { model?.browseFolder(folder.id) } label: {
            content(stats: stats, changed: changed)
        }
        .buttonStyle(FolderCardStyle(hovering: hovering, targeted: targeted, reduceMotion: reduceMotion))
        .onHover { hovering = $0 }
        .contextMenu {
            if let model { FolderRowMenu(model: model, folder: folder) }
        }
        .modifier(FolderDropTarget(folderID: folder.id, targeted: $targeted))
        .draggable(dragPayload())
        .help(model?.folderPathName(folder.id) ?? folder.name)
        .accessibilityLabel(Text(verbatim: folder.name))
        .accessibilityValue(Text(verbatim: [stats, changed, folder.isPinned ? String(localized: "Pinned") : nil]
            .compactMap { $0 }.joined(separator: ", ")))
        .accessibilityHint("Opens the folder")
        .accessibilityAction(named: folder.isPinned ? "Unpin" : "Pin to Top") {
            model?.setFolderPinned(folder.id, !folder.isPinned)
        }
        .accessibilityAction(named: "Edit Folder…") { model?.editFolder(folder.id) }
        .axLeaf("FolderCard.\(folder.id.uuidString)")
    }

    private func content(stats: String, changed: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                FolderTile(symbol: folder.symbolName, tint: folder.tint)
                Spacer(minLength: DS.Spacing.small)
                if folder.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(DS.Color.secondaryText)
                        .accessibilityHidden(true)
                }
            }
            Text(verbatim: folder.name)
                .font(DS.Font.heading)
                .foregroundStyle(DS.Color.primaryText)
                .lineLimit(1)
                .padding(.top, DS.Spacing.small)
            Text(verbatim: stats)
                .font(DS.Font.secondaryDigits)
                .foregroundStyle(DS.Color.secondaryText)
                .lineLimit(1)
                .padding(.top, DS.Spacing.hair)
            Text(verbatim: changed ?? " ")
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .lineLimit(1)
        }
        .padding(DS.Spacing.medium)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Evaluated when the drag starts, which is when the drop targets need to know which folder is moving.
    private func dragPayload() -> FolderDragItem {
        model?.draggingFolderID = folder.id
        return FolderDragItem(id: folder.id)
    }
}

private struct FolderCardStyle: ButtonStyle {
    let hovering: Bool
    let targeted: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.regular, style: .continuous)
        let shadow = hovering ? DS.Elevation.cardHover : DS.Elevation.card
        return configuration.label
            .background {
                shape
                    .fill(targeted ? DS.Color.accent.opacity(0.18) : DS.Palette.surface)
                    .shadow(color: shadow.color, radius: shadow.radius, y: shadow.y)
            }
            .overlay {
                shape.strokeBorder(
                    targeted ? DS.Color.accent : hovering ? DS.Color.primaryText.opacity(0.16) : DS.Palette.divider,
                    lineWidth: targeted ? 2 : 1
                )
            }
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .visualEffect { content, _ in content.offset(y: hovering && !targeted ? -2 : 0) }
            .animation(reduceMotion ? nil : DS.Motion.rowState, value: hovering)
    }
}

/// A folder anywhere outside the sidebar takes the same drops its sidebar row does: rows, folders and files.
struct FolderDropTarget: ViewModifier {
    let folderID: UUID
    @Binding var targeted: Bool
    @Environment(AppModel.self) private var model: AppModel?

    func body(content: Content) -> some View {
        if let model {
            content.onDrop(of: FolderDrop.types, delegate: FolderRowDropDelegate(folderID: folderID, model: model) { targeted = $0 })
        } else {
            content
        }
    }
}

/// Where a subfolder sits, above its page's title: Library, then each parent, each one a link and a drop target.
struct FolderBreadcrumbs: View {
    let folderID: UUID
    @Environment(AppModel.self) private var model

    var body: some View {
        let ancestors = model.libraryFolders.ancestors(of: folderID)
        HStack(spacing: DS.Spacing.tight) {
            Button("Library") { model.goHome() }
                .buttonStyle(FolderCrumbStyle(targeted: false))
                .axLeaf("Crumb.Library")
            ForEach(ancestors) { folder in
                chevron
                FolderCrumb(folder: folder)
            }
            chevron
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Path")
        .axBranch("Breadcrumbs")
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(DS.Color.secondaryText.opacity(0.7))
            .accessibilityHidden(true)
    }
}

private struct FolderCrumb: View {
    let folder: LibraryFolder
    @Environment(AppModel.self) private var model
    @State private var targeted = false

    var body: some View {
        Button { model.browseFolder(folder.id) } label: {
            HStack(spacing: DS.Spacing.tight) {
                FolderGlyph(symbol: folder.symbolName, tint: folder.tint, size: 11)
                Text(verbatim: folder.name)
            }
        }
        .buttonStyle(FolderCrumbStyle(targeted: targeted))
        .modifier(FolderDropTarget(folderID: folder.id, targeted: $targeted))
        .axLeaf("Crumb.\(folder.id.uuidString)")
    }
}

private struct FolderCrumbStyle: ButtonStyle {
    let targeted: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DS.Font.secondary)
            .foregroundStyle(hovering || targeted ? DS.Color.primaryText : DS.Color.secondaryText)
            .lineLimit(1)
            .padding(.horizontal, DS.Spacing.snug)
            .padding(.vertical, DS.Spacing.hair)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                    .fill(targeted ? DS.Color.accent.opacity(0.22) : hovering ? DS.Palette.surfaceHover : .clear)
            )
            .padding(.horizontal, -DS.Spacing.snug)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// The folder a transcript is filed in, as a chip on its row and under its title; a click opens Move to Folder.
struct FolderChip: View {
    let badge: LibraryFolderBadge
    let entryID: LibraryEntry.ID
    var onAccent = false
    var large = false
    /// Set by a host that opens the popover itself, as the title's VoiceOver action does; such a chip ignores the bridge's requests.
    var isOpen: Binding<Bool>?

    @Environment(AppModel.self) private var model: AppModel?
    @State private var ownOpen = false

    private var open: Binding<Bool> { isOpen ?? $ownOpen }

    var body: some View {
        Button { open.wrappedValue = true } label: {
            HStack(spacing: 3) {
                FolderGlyph(symbol: badge.symbolName, tint: badge.tint, size: large ? 11 : 9.5, onAccent: onAccent)
                Text(verbatim: LibraryFilterBar.capped(badge.name))
                    .lineLimit(1)
            }
            .font(large ? DS.Font.secondary : DS.Font.caption)
            .foregroundStyle(onAccent ? DS.Color.onAccent : DS.Color.secondaryText)
            .padding(.horizontal, DS.Spacing.snug)
            .padding(.vertical, large ? 2 : 1)
            .background(Capsule(style: .continuous).fill(fill))
            .contentShape(Capsule(style: .continuous))
            .fixedSize()
        }
        .buttonStyle(WashOverButtonStyle(tinted: onAccent))
        .popover(isPresented: open, arrowEdge: .bottom) {
            FolderMovePopover(entryID: entryID) { open.wrappedValue = false }
        }
        .help(String(localized: "In \(badge.path). Click to move it."))
        .accessibilityLabel(Text("Folder: \(badge.path)"))
        .accessibilityHint("Moves it to another folder")
        .onChange(of: model?.folderMoveRequest) { _, request in
            guard isOpen == nil, request == entryID else { return }
            ownOpen = true
            model?.folderMoveRequest = nil
        }
        .axLeaf("Chip.Folder")
    }

    private var fill: Color {
        if onAccent { return DS.Color.onAccentWash }
        return badge.tint?.color.opacity(0.14) ?? DS.Palette.subtleFill
    }
}

/// Move to Folder as a popover: every folder with its look, the current one checked, then New Folder… and Remove from Folder.
struct FolderMovePopover: View {
    let entryID: LibraryEntry.ID
    let close: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        let tree = model.libraryFolders
        let current = model.libraryEntry(id: entryID).flatMap { tree.folderID(of: $0) }
        VStack(alignment: .leading, spacing: 0) {
            SectionCaption("Move to Folder")
                .padding(.horizontal, DS.Spacing.regular)
                .padding(.top, DS.Spacing.regular)
                .padding(.bottom, DS.Spacing.tight)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(tree.paths(), id: \.folder.id) { item in
                        row(item.folder, depth: item.path.split(separator: "/").count - 1, current: current == item.folder.id) {
                            model.fileEntries([entryID], in: item.folder.id)
                            close()
                        }
                    }
                }
                .padding(.horizontal, DS.Spacing.tight)
            }
            .frame(maxHeight: 300)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
                .padding(.vertical, DS.Spacing.tight)
            VStack(alignment: .leading, spacing: 0) {
                action("New Folder…", systemImage: "folder.badge.plus") {
                    close()
                    model.askForNewFolder(.entries([entryID]))
                }
                .axLeaf("MenuItem.NewFolder")
                if current != nil {
                    action("Remove from Folder", systemImage: "folder.badge.minus") {
                        model.fileEntries([entryID], in: nil)
                        close()
                    }
                    .axLeaf("MenuItem.RemoveFromFolder")
                }
            }
            .padding(.horizontal, DS.Spacing.tight)
            .padding(.bottom, DS.Spacing.small)
        }
        .frame(width: 260)
        .axBranch("FolderMove")
    }

    private func row(_ folder: LibraryFolder, depth: Int, current: Bool, choose: @escaping () -> Void) -> some View {
        Button(action: choose) {
            HStack(spacing: DS.Spacing.small) {
                FolderGlyph(symbol: folder.symbolName, tint: folder.tint, size: 12)
                    .frame(width: 16)
                Text(verbatim: folder.name)
                    .lineLimit(1)
                Spacer(minLength: DS.Spacing.small)
                if current {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.Color.accent)
                }
            }
            .padding(.leading, CGFloat(depth) * DS.Spacing.medium)
        }
        .buttonStyle(FolderPopoverRowStyle())
        .disabled(current)
        .accessibilityAddTraits(current ? .isSelected : [])
        .axLeaf("Folder.\(folder.id.uuidString)")
    }

    private func action(_ title: LocalizedStringKey, systemImage: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: DS.Spacing.small) {
                Image(systemName: systemImage)
                    .font(.system(size: 12))
                    .foregroundStyle(DS.Color.secondaryText)
                    .frame(width: 16)
                Text(title)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(FolderPopoverRowStyle())
    }
}

private struct FolderPopoverRowStyle: ButtonStyle {
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DS.Font.body)
            .foregroundStyle(DS.Color.primaryText)
            .padding(.horizontal, DS.Spacing.small)
            .frame(height: 26)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                    .fill(hovering && isEnabled ? DS.Palette.surfaceHover : .clear)
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}
