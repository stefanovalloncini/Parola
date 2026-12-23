import SwiftUI
import ParolaCore

/// Test seam: counts a Library page header's body passes, so a test can tell what makes it run.
@MainActor
final class LibraryHeaderPasses {
    private(set) var count = 0

    func note() {
        count += 1
    }
}

extension EnvironmentValues {
    @Entry var libraryHeaderPasses: LibraryHeaderPasses?
}

/// The Library page's title and what it holds, with the menus that narrow and order the list.
struct LibraryPageHeader: View {
    /// A person only takes the title over an unset category; narrowed within one, the category keeps it.
    static func title(category: EntryCategory?, personName: String?, folderName: String? = nil, labelName: String? = nil) -> String {
        if let folderName { return folderName }
        if let category { return String(localized: String.LocalizationValue(libraryCategoryName(category))) }
        return personName ?? labelName ?? String(localized: "Library")
    }

    /// Folds only when the row laid out unfolded, subtitle whole, is wider than the header; 0 is a row not measured yet.
    static func foldsFilters(unfoldedRowWidth: CGFloat, rowWidth: CGFloat) -> Bool {
        rowWidth > 0 && unfoldedRowWidth > rowWidth
    }

    /// What gives way as the header narrows, in order: the settings chip shrinks to its icon, then the filters go into More.
    enum Fold {
        case unfolded
        case intake
        case filters
    }

    static func fold(unfoldedRowWidth: CGFloat, intakeFoldedRowWidth: CGFloat, rowWidth: CGFloat) -> Fold {
        guard foldsFilters(unfoldedRowWidth: unfoldedRowWidth, rowWidth: rowWidth) else { return .unfolded }
        return foldsFilters(unfoldedRowWidth: intakeFoldedRowWidth, rowWidth: rowWidth) ? .filters : .intake
    }

    /// The subtitle as VoiceOver reads it, with the length in words.
    static func spokenSubtitle(
        count: Int, totalSeconds: Double, category: EntryCategory? = nil, isMe: Bool = false, lastChange: String? = nil,
        bundle: Bundle = .main, locale: Locale = AppFormat.locale
    ) -> String {
        guard count > 0 else { return lastChange ?? "" }
        let spoken = LibraryRowFormat.spokenSubtitle(
            count: count, totalSeconds: totalSeconds, category: category, bundle: bundle, locale: locale
        )
        if let lastChange { return "\(spoken), \(lastChange)" }
        return isMe ? "\(spoken), \(String(localized: "This is you", bundle: bundle))" : spoken
    }

    /// Counts the rows on screen and says "This is you" on one's own page; a folder page adds when those rows last changed.
    static func subtitle(
        count: Int, totalSeconds: Double, category: EntryCategory? = nil, isMe: Bool = false, lastChange: String? = nil,
        bundle: Bundle = .main
    ) -> String {
        guard count > 0 else { return lastChange ?? "" }
        let counted = LibraryRowFormat.subtitle(count: count, totalSeconds: totalSeconds, category: category, bundle: bundle)
        if let lastChange { return "\(counted) · \(lastChange)" }
        return isMe ? "\(counted) · \(String(localized: "This is you", bundle: bundle))" : counted
    }

    let title: String
    let subtitle: String
    var spokenSubtitle: String?
    let subtitleHelp: String?
    var personPage: Person?
    /// The folder this page is, which More acts on; its menu shows even with nothing to narrow.
    var folderPage: LibraryFolder?
    let filters: LibraryFilterBar
    /// An empty page has nothing to narrow or order; a filter already on stays so it can be cleared.
    let showsListControls: Bool
    /// The Dictations page's History | Saved picker stands beside the title, where it is on both of its pages.
    var showsDictationsPicker = false
    /// Whether the next run's settings chip sits in the control row.
    var showsIntakeSettings = false
    /// Whether this is the Library page itself, where a hidden shortcut row can be brought back.
    var offersShortcuts = false
    /// Whether results or a page stand over the list this header belongs to, so its controls offer no tips.
    var isCovered = false
    /// Passed through unread, so a row click redraws the bulk actions and not the header around them.
    let selection: Binding<Set<LibraryEntry.ID>>
    @Binding var pendingBulkDelete: Bool

    // Optional: AppKit can build a List cell after SwiftUI tore the List down, and a required read traps "No Observable object of type AppModel found".
    @Environment(AppModel.self) private var model: AppModel?
    @Environment(\.libraryHeaderPasses) private var passes
    @State private var rowWidth: CGFloat = 0
    @State private var unfoldedRowWidth: CGFloat = 0
    @State private var intakeFoldedRowWidth: CGFloat = 0
    @State private var photoDropTargeted = false

    private var hasSubtitle: Bool { !subtitle.isEmpty }

    var body: some View {
        let _ = passes?.note()
        HStack(spacing: DS.Spacing.regular) {
            if let personPage {
                PersonAvatar(
                    name: personPage.name, colorIndex: personPage.colorIndex, side: DS.Library.avatarPage, form: .header,
                    photo: model?.peopleController.personPhotos[personPage.id]
                )
                .overlay {
                    if photoDropTargeted { Circle().strokeBorder(DS.Color.accent, lineWidth: 2) }
                }
                .dropDestination(for: URL.self) { urls, _ in
                    model?.peopleController.dropPersonPhoto(urls, for: personPage.id) ?? false
                } isTargeted: { photoDropTargeted = $0 }
            } else if let folderPage {
                FolderTile(symbol: folderPage.symbolName, tint: folderPage.tint, side: DS.Library.avatarPage)
            }
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                if hasSubtitle {
                    titleLine
                }
                row(fold: Self.fold(unfoldedRowWidth: unfoldedRowWidth, intakeFoldedRowWidth: intakeFoldedRowWidth, rowWidth: rowWidth))
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
                    // Copies nobody sees or reaches, measured so the header knows before it would overflow.
                    .background(alignment: .leading) {
                        ZStack(alignment: .leading) {
                            measuredRow(.unfolded) { unfoldedRowWidth = $0 }
                            measuredRow(.intake) { intakeFoldedRowWidth = $0 }
                        }
                    }
            }
        }
    }

    private func measuredRow(_ fold: Fold, into width: @escaping (CGFloat) -> Void) -> some View {
        row(fold: fold)
            .fixedSize()
            .hidden()
            .accessibilityHidden(true)
            .environment(nil as TipCenter?)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width($0) }
    }

    private var titleLine: some View {
        HStack(spacing: DS.Spacing.regular) {
            titleText
            if showsDictationsPicker { DictationsPagePicker() }
        }
    }

    private var titleText: some View {
        Text(verbatim: title)
            .font(DS.Font.display)
            .tracking(DS.Tracking.display)
            .foregroundStyle(DS.Color.primaryText)
            .lineLimit(1)
            .truncationMode(.tail)
            .accessibilityAddTraits(.isHeader)
    }

    /// The controls ride the subtitle's line; a page with no subtitle puts them on the title's, so none is left alone on a row of its own.
    private func row(fold: Fold) -> some View {
        HStack(alignment: hasSubtitle ? .lastTextBaseline : .center, spacing: DS.Spacing.small) {
            if hasSubtitle {
                Text(verbatim: subtitle)
                    .font(DS.Font.secondaryDigits)
                    .foregroundStyle(DS.Color.secondaryText)
                    .lineLimit(1)
                    .modifier(OptionalHelp(help: subtitleHelp))
                    .accessibilityLabel(Text(verbatim: spokenSubtitle ?? subtitle))
            } else {
                titleLine
            }
            Spacer(minLength: DS.Spacing.regular)
            controls(fold: fold)
        }
        .frame(minHeight: 22)
    }

    private var showsFilters: Bool {
        showsListControls || filters.isFiltering
    }

    @ViewBuilder
    private func controls(fold: Fold) -> some View {
        if showsIntakeSettings {
            IntakeSettingsButton(iconOnly: fold != .unfolded)
            if showsFilters || showsListControls { ChipGroupDivider() }
        }
        LibraryBulkActions(selection: selection, pendingBulkDelete: $pendingBulkDelete)
        if showsFilters, fold != .filters {
            filters
        }
        if showsListControls, let model {
            sortMenu(model)
            if fold != .filters { LibraryLayoutPicker(model: model, offersTip: !isCovered) }
        }
        if showsFilters || showsDictationsPicker || folderPage != nil {
            LibraryHeaderMore(
                filters: filters, folded: fold == .filters, offersShortcuts: offersShortcuts, personPage: personPage,
                folderPage: folderPage, showsDictationsPicker: showsDictationsPicker,
                offersLayout: fold == .filters && showsListControls
            )
        }
    }

    /// Idle whatever the order, since ordering isn't filtering; an order other than Newest First is named on the chip.
    private func sortMenu(_ model: AppModel) -> some View {
        @Bindable var settings = model.settings
        return Menu {
            Picker("Sort", selection: $settings.librarySortOrder) {
                ForEach(LibrarySortOrder.allCases) { order in
                    Text(LocalizedStringKey(order.label)).tag(order)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Toggle("Group by Date", isOn: $settings.libraryGroupsByDate)
                .disabled(!model.settings.librarySortOrder.isChronological)
                .axLeaf("MenuItem.GroupByDate")
        } label: {
            Label(
                model.settings.librarySortOrder == .newest ? LocalizedStringKey("Sort") : LocalizedStringKey(model.settings.librarySortOrder.label),
                systemImage: "arrow.up.arrow.down"
            )
        }
        .labelStyle(.titleAndIcon)
        .filterChip()
        .help("Sort")
        .accessibilityLabel("Sort")
        .accessibilityValue(model.settings.librarySortOrder == .newest ? Text(verbatim: "") : Text(LocalizedStringKey(model.settings.librarySortOrder.label)))
        .axLeaf("Menu.Sort")
    }
}

/// More holds Language, folded filters and the page's own actions; with only Dictation Settings… left it is a gear chip.
private struct LibraryHeaderMore: View {
    let filters: LibraryFilterBar
    let folded: Bool
    let offersShortcuts: Bool
    let personPage: Person?
    let folderPage: LibraryFolder?
    let showsDictationsPicker: Bool
    /// The List | Grid choice, which goes into More with the filters when the header is too narrow for it.
    let offersLayout: Bool

    @Environment(AppModel.self) private var model: AppModel?

    private var offersShowShortcuts: Bool {
        guard offersShortcuts, let model else { return false }
        return model.shortcuts.showsNowhere(sidebarVisible: model.mainSidebar.visibility != .detailOnly)
    }

    var body: some View {
        let inside = filters.presented(as: folded ? .submenus : .language)
        let showsFilters = folded || inside.showsLanguage
        if showsFilters || offersShowShortcuts || personPage != nil || folderPage != nil {
            menu(inside: inside, showsFilters: showsFilters)
        } else if showsDictationsPicker {
            DictationSettingsChip()
        }
    }

    private func menu(inside: LibraryFilterBar, showsFilters: Bool) -> some View {
        let filtersInside = folded && filters.isFiltering
        return Menu {
            Group {
                if offersLayout, let model {
                    Picker("Layout", selection: Binding(get: { model.settings.libraryLayout }, set: { model.settings.libraryLayout = $0 })) {
                        ForEach(LibraryLayout.allCases) { layout in
                            Label(LocalizedStringKey(layout.title), systemImage: layout.symbol).tag(layout)
                        }
                    }
                    .pickerStyle(.inline)
                    .axLeaf("MenuItem.Layout")
                    Divider()
                }
                if showsFilters {
                    inside
                    if offersShowShortcuts || personPage != nil || folderPage != nil || showsDictationsPicker {
                        Divider()
                    }
                }
                if offersShowShortcuts {
                    Button { model?.shortcuts.setLibraryPage(.whenSidebarHidden) } label: {
                        Label("Show Shortcuts", systemImage: "square.grid.2x2")
                    }
                    .axLeaf("MenuItem.ShowShortcuts")
                }
                if let personPage {
                    Button { model?.peopleController.managePerson(.rename(personPage.id)) } label: {
                        Label("Rename…", systemImage: "pencil")
                    }
                    .axLeaf("MenuItem.RenamePerson")
                    Button { model?.openSettings(route: .people) } label: {
                        Label("Show in Settings", systemImage: "gearshape")
                    }
                    .axLeaf("MenuItem.ShowPersonInSettings")
                    Button { model?.peopleController.showingPeopleSheet = true } label: {
                        Label("Manage People…", systemImage: DS.Symbol.people)
                    }
                    .axLeaf("MenuItem.ManagePeople")
                }
                if let folderPage {
                    Button { model?.askForNewFolder(.subfolder(folderPage.id)) } label: {
                        Label("New Subfolder…", systemImage: "folder.badge.plus")
                    }
                    .axLeaf("MenuItem.NewSubfolder")
                    Button { model?.editFolder(folderPage.id) } label: {
                        Label("Edit Folder…", systemImage: "paintpalette")
                    }
                    .axLeaf("MenuItem.EditFolder")
                    if let model { FolderPinButton(model: model, folder: folderPage) }
                    Divider()
                    Button(role: .destructive) { model?.requestDeleteFolder(folderPage.id) } label: {
                        Label("Delete Folder…", systemImage: "trash")
                    }
                    .axLeaf("MenuItem.DeleteFolder")
                }
                if showsDictationsPicker {
                    Button { model?.openSettings(route: .dictation) } label: {
                        Label("Dictation Settings…", systemImage: "gearshape")
                    }
                    .axLeaf("MenuItem.DictationSettings")
                }
            }
            .menuIcons()
        } label: {
            // Set in a line of text, so the chip is as tall as the others.
            Text(Image(systemName: "ellipsis"))
        }
        .labelStyle(.titleAndIcon)
        .filterChip(showsChevron: false)
        .overlay(alignment: .topTrailing) {
            if filtersInside {
                Circle()
                    .fill(DS.Color.accent)
                    .frame(width: 6, height: 6)
                    .overlay(Circle().strokeBorder(DS.Palette.page, lineWidth: 1))
                    .offset(y: -1)
                    .accessibilityHidden(true)
            }
        }
        .help("More")
        .accessibilityLabel("More")
        .accessibilityValue(filtersInside ? Text("Filters on") : Text(verbatim: ""))
        .axLeaf("Menu.More")
    }
}
