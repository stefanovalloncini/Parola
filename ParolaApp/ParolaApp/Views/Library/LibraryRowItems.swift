import AppKit
import SwiftUI
import ParolaCore

/// One item of a library row's menu. The right-click menu, the row's … and VoiceOver's Actions all list these, in this order.
enum LibraryRowItem: Hashable {
    case open, openInNewWindow, reveal, copySourceLink
    case rename, pin, labels, moveToFolder, category, linkToEvent
    case export, exportFormats, exportAudio, share, sendTo
    case transcribeAgain, generateCards
    case askAbout, runPrompt
    case trimAudio, keepAudio, stopKeepingAudio, deleteAudio, delete

    /// The menu's groups for these entries, with a divider between two.
    @MainActor
    static func groups(for entries: [LibraryEntry], model: AppModel) -> [[LibraryRowItem]] {
        guard !entries.isEmpty else { return [] }
        let one = entries.count == 1
        var organise: [LibraryRowItem] = one ? [.rename, .pin, .labels, .moveToFolder] : [.pin, .labels, .moveToFolder]
        if !LibraryRowMenu.moveTargets(for: entries, features: model.features).isEmpty { organise.append(.category) }
        if one, model.calendarMeetings.offersEvent(for: entries[0]) { organise.append(.linkToEvent) }
        var send: [LibraryRowItem] = one ? [.export, .exportAudio, .share] : [.exportFormats, .share]
        if model.delivery.destinationsEnabled { send.append(.sendTo) }
        let linked = one && AppModel.sourceLink(of: entries[0]) != nil
        let open: [LibraryRowItem] = one ? [.open, .openInNewWindow, .reveal] + (linked ? [.copySourceLink] : []) : [.reveal]
        let trim: [LibraryRowItem] = one ? [.trimAudio] : []
        let audio: [LibraryRowItem] = trim + keepItems(for: entries, model: model) + [.deleteAudio, .delete]
        return [open, organise, send, redoItems(model: model), askItems(model: model), audio].filter { !$0.isEmpty }
    }

    /// Keep Audio unless every row with audio is kept already, and only while audio goes by age: at Never there is nothing to keep it from.
    @MainActor
    private static func keepItems(for entries: [LibraryEntry], model: AppModel) -> [LibraryRowItem] {
        let withAudio = entries.filter(AppModel.hasStoredAudio)
        guard model.audioRemoval.retention.days > 0, !withAudio.isEmpty else { return [] }
        return withAudio.allSatisfy { model.audioRemoval.keptForGood.contains($0.id) } ? [.stopKeepingAudio] : [.keepAudio]
    }

    /// What a page header's More offers for a selection.
    @MainActor
    static func selectionGroups(model: AppModel) -> [[LibraryRowItem]] {
        [[.labels] + (model.delivery.destinationsEnabled ? [.sendTo] : []), redoItems(model: model), askItems(model: model)].filter { !$0.isEmpty }
    }

    @MainActor
    private static func askItems(model: AppModel) -> [LibraryRowItem] {
        model.features.isEnabled(.ai) ? [.askAbout, .runPrompt] : []
    }

    @MainActor
    private static func redoItems(model: AppModel) -> [LibraryRowItem] {
        (model.features.isEnabled(.batch) ? [.transcribeAgain] : []) + (model.features.isEnabled(.ai) ? [.generateCards] : [])
    }

    @MainActor
    func title(for entries: [LibraryEntry]) -> String {
        switch self {
        case .open: String(localized: "Open")
        case .openInNewWindow: String(localized: "Open in New Window")
        case .reveal: String(localized: "Reveal in Finder")
        case .copySourceLink: String(localized: "Copy Source Link")
        case .rename: String(localized: "Rename…")
        case .pin: LibraryRowsTarget.pins(entries) ? String(localized: "Pin") : String(localized: "Unpin")
        case .labels: String(localized: "Labels")
        case .moveToFolder: String(localized: "Move to Folder")
        case .category: String(localized: "Category")
        case .linkToEvent: String(localized: "Link to Calendar Event…")
        case .export: String(localized: "Export…")
        case .exportFormats: String(localized: "Export")
        case .exportAudio: String(localized: "Export Audio…")
        case .share: String(localized: "Share…")
        case .sendTo: String(localized: "Send to")
        case .transcribeAgain: String(localized: "Transcribe Again")
        case .generateCards:
            entries.count == 1 ? String(localized: "Generate AI Title and Summary") : String(localized: "Generate AI Titles and Summaries")
        case .askAbout: entries.count == 1 ? String(localized: "Ask About This…") : String(localized: "Ask About These…")
        case .runPrompt: String(localized: "Run Prompt")
        case .trimAudio: String(localized: "Trim Audio…")
        case .keepAudio: String(localized: "Keep Audio")
        case .stopKeepingAudio: String(localized: "Stop Keeping Audio")
        case .deleteAudio: String(localized: "Delete Audio…")
        case .delete: entries.count == 1 ? String(localized: "Delete") : RecentlyDeletedCopy.deleteSelection(entries.count)
        }
    }

    @MainActor
    func symbol(for entries: [LibraryEntry]) -> String {
        switch self {
        case .open: "arrow.up.forward.square"
        case .openInNewWindow: "macwindow.badge.plus"
        case .reveal: "finder"
        case .copySourceLink: "link"
        case .rename: "pencil"
        case .pin: LibraryRowsTarget.pins(entries) ? "pin" : "pin.slash"
        case .labels: "tag"
        case .moveToFolder: "folder"
        case .category: "rectangle.stack"
        case .linkToEvent: "calendar"
        case .export, .exportFormats: DS.Symbol.export
        case .exportAudio: "waveform"
        case .share: "square.and.arrow.up"
        case .sendTo: "paperplane"
        case .transcribeAgain: "arrow.clockwise"
        case .generateCards: "sparkles"
        case .askAbout: "bubble.left.and.text.bubble.right"
        case .runPrompt: "text.bubble"
        case .trimAudio: "scissors"
        case .keepAudio: "speaker.wave.2"
        case .stopKeepingAudio: "speaker"
        case .deleteAudio: "speaker.slash"
        case .delete: "trash"
        }
    }

    @MainActor
    func isEnabled(for entries: [LibraryEntry], model: AppModel) -> Bool {
        switch self {
        case .exportAudio, .transcribeAgain: entries.contains(where: AppModel.hasStoredAudio)
        case .trimAudio: entries.count == 1 && model.canTrimAudio(of: entries[0].id)
        case .deleteAudio: entries.contains { model.canDeleteAudio(of: $0.id) }
        case .generateCards: model.isAIAvailable(for: .cardMetadata)
        default: true
        }
    }
}

/// What a row's items do, the same from the menu and from VoiceOver.
@MainActor
struct LibraryRowActions {
    let model: AppModel
    let entries: [LibraryEntry]
    var rename: (LibraryEntry) -> Void = { _ in }
    var delete: (Set<LibraryEntry.ID>) -> Void = { _ in }

    var ids: [LibraryEntry.ID] { entries.map(\.id) }

    func perform(_ item: LibraryRowItem) {
        switch item {
        case .open: if let id = ids.first { model.openEntryFromLibrary(id, inNewWindow: false) }
        case .openInNewWindow: if let id = ids.first { model.openEntryWindow(id) }
        case .reveal: NSWorkspace.shared.activateFileViewerSelecting(entries.map(\.bundleURL))
        case .copySourceLink: if let id = ids.first { model.copySourceLink(of: id) }
        case .rename: if let entry = entries.first { rename(entry) }
        case .pin: model.setPinned(LibraryRowsTarget.pins(entries), for: ids)
        case .linkToEvent: if let entry = entries.first { model.calendarMeetings.askForEvent(of: entry) }
        case .export: if let id = ids.first { model.exportEntryFromLibrary(id) }
        case .exportAudio: if let id = ids.first { model.exportAudio(of: id) }
        case .transcribeAgain: model.askToTranscribeEntriesAgain(ids)
        case .generateCards: model.generateCardMetadata(for: ids)
        case .askAbout: model.askAboutEntries(ids)
        case .trimAudio: if let id = ids.first { model.openTrimSheet(for: id) }
        case .keepAudio: model.audioRemoval.setKeepsAudio(true, for: entries.filter(AppModel.hasStoredAudio).map(\.id))
        case .stopKeepingAudio: model.audioRemoval.setKeepsAudio(false, for: ids)
        case .deleteAudio: Task { await model.askToDeleteAudio(ofEntries: ids) }
        case .delete: delete(Set(ids))
        case .share: shareFromAccessibility()
        case .labels, .moveToFolder, .category, .exportFormats, .sendTo, .runPrompt:
            let submenu = LibraryRowSubmenu(item: item, model: model, entries: entries).menuIcons().environment(model)
            AccessibilityMenu.popUp(NSHostingMenu(rootView: submenu))
        }
    }

    /// The menu's Share is a share submenu; VoiceOver's opens the system share picker on the same text files.
    private func shareFromAccessibility() {
        Task {
            var files: [URL] = []
            for file in shareFiles { if let url = try? await file.write() { files.append(url) } }
            guard !files.isEmpty, let view = (NSApp.keyWindow ?? NSApp.mainWindow)?.contentView else { return }
            let anchor = NSRect(x: view.bounds.midX, y: view.bounds.maxY - 1, width: 1, height: 1)
            NSSharingServicePicker(items: files).show(relativeTo: anchor, of: view, preferredEdge: .minY)
        }
    }

    var shareFiles: [LibraryEntryShareFile] {
        let finder = PersonalDataHider(model).finder
        let model = model
        return entries.map { entry in
            LibraryEntryShareFile(
                title: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: model.settings.showAITitles), bundleURL: entry.bundleURL,
                finder: finder, hidden: { [weak model] in if let model { PersonalDataHider.note($0, on: model) } }
            )
        }
    }
}

/// One menu item: a button, or a submenu holding `LibraryRowSubmenu`.
struct LibraryRowItemView: View {
    let item: LibraryRowItem
    let actions: LibraryRowActions

    var body: some View {
        let entries = actions.entries
        let label = Label(item.title(for: entries), systemImage: item.symbol(for: entries))
        switch item {
        case .share:
            ShareLink(items: actions.shareFiles, preview: { SharePreview($0.previewTitle) })
        case .labels, .moveToFolder, .category, .exportFormats, .sendTo, .runPrompt:
            Menu {
                LibraryRowSubmenu(item: item, model: actions.model, entries: entries)
            } label: {
                label
            }
            .axLeaf("Row.Menu.\(item)")
        case .delete:
            Button(role: .destructive) { actions.perform(item) } label: { label }
                .axLeaf("Row.MenuItem.\(item)")
        default:
            Button { actions.perform(item) } label: { label }
                .disabled(!item.isEnabled(for: entries, model: actions.model))
                .axLeaf("Row.MenuItem.\(item)")
        }
    }

}

/// What a submenu item holds, inside the menu or opened on its own from VoiceOver's Actions.
struct LibraryRowSubmenu: View {
    let item: LibraryRowItem
    let model: AppModel
    let entries: [LibraryEntry]

    var body: some View {
        let ids = entries.map(\.id)
        switch item {
        case .labels: LibraryLabelItems(model: model, ids: ids)
        case .moveToFolder: EntryFolderMenuItems(model: model, entries: entries)
        case .category: LibraryCategoryItems(model: model, entries: entries)
        case .sendTo: SendToItems(model: model, entryIDs: ids)
        case .runPrompt:
            ForEach(model.promptsOverEntries) { prompt in
                Button(prompt.displayName()) { model.runPrompt(prompt, overEntries: ids) }
            }
        case .exportFormats:
            ForEach(ExportFormat.allCases) { format in
                Button(format.menuTitle()) {
                    model.bulkExportEntries(ids: Set(ids), format: format)
                }
            }
        default: EmptyView()
        }
    }
}

extension ExportFormat {
    /// The format as an export menu names it, such as "Plain Text (.txt)".
    func menuTitle(bundle: Bundle = .main) -> String {
        "\(String(localized: String.LocalizationValue(displayName), bundle: bundle)) (.\(fileExtension))"
    }
}

/// A label is checked when every entry carries it; choosing it adds it to all, or takes it off when all carry it.
struct LibraryLabelItems: View {
    let model: AppModel
    let ids: [LibraryEntry.ID]

    var body: some View {
        let labels = model.labels
        let known = labels.allKnownLabels
        let missing = Set(labels.labelsToAdd(to: ids))
        ForEach(known, id: \.self) { label in
            Toggle(isOn: Binding(
                get: { !missing.contains(label) },
                set: { on in
                    if on { labels.addLabel(label, to: ids) } else { labels.removeLabel(label, from: ids) }
                }
            )) {
                LabelMenuTitle(label, tint: labels.tint(of: label))
            }
        }
        if !known.isEmpty { Divider() }
        Button(String(localized: "New Label…")) { labels.askForNewLabel(for: ids) }
            .axLeaf("Menu.Selection.NewLabel")
    }
}

/// The section an entry sits in, as the Stage's Category menu names it, with the current one checked.
struct LibraryCategoryItems: View {
    let model: AppModel
    let entries: [LibraryEntry]

    var body: some View {
        let shared = Set(entries.map(\.category))
        let ids = entries.map(\.id)
        ForEach(EntryCategory.shown(by: model.features), id: \.self) { category in
            Toggle(isOn: Binding(get: { shared == [category] }, set: { _ in model.moveEntries(ids, to: category) })) {
                Text(verbatim: TakeCategoryPicker.title(for: category))
            }
            .disabled(shared == [category])
        }
    }
}

/// VoiceOver's way into a row's menu: Show Menu opens all of it, and the Actions rotor lists its items.
struct LibraryRowAccessibility: ViewModifier {
    let model: AppModel?
    let entry: LibraryEntry
    let menuEntries: () -> [LibraryEntry]
    let rename: (LibraryEntry) -> Void
    let delete: (Set<LibraryEntry.ID>) -> Void
    /// Set on a search result, whose matches are then actions of their own.
    var openHit: ((LibrarySearchHit) -> Void)?

    func body(content: Content) -> some View {
        content
            .accessibilityAction { model?.openEntryFromLibrary(entry.id, inNewWindow: false) }
            .accessibilityActions {
                if let model { LibraryRowActionButtons(model: model, entry: entry, rename: rename, delete: delete, openHit: openHit) }
            }
            .accessibilityAction(.showMenu) {
                guard let model else { return }
                let menu = LibraryRowMenu(model: model, entries: menuEntries(), rename: rename, delete: delete)
                AccessibilityMenu.popUp(NSHostingMenu(rootView: menu.environment(model)))
            }
    }
}

/// The row's menu items as named actions, in the menu's order and wording; the dimmed ones are left out.
struct LibraryRowActionButtons: View {
    let model: AppModel
    let entry: LibraryEntry
    let rename: (LibraryEntry) -> Void
    let delete: (Set<LibraryEntry.ID>) -> Void
    var openHit: ((LibrarySearchHit) -> Void)?

    var body: some View {
        let entries = [entry]
        let actions = LibraryRowActions(model: model, entries: entries, rename: rename, delete: delete)
        OrderedActionButtons(items: hits + LibraryRowItem.groups(for: entries, model: model).joined().map { item in
            MenuActionItem(
                id: "\(item)", title: Text(verbatim: item.title(for: entries)),
                isEnabled: { item.isEnabled(for: entries, model: model) }, perform: { actions.perform(item) }
            )
        })
    }

    private var hits: [MenuActionItem] {
        guard let openHit else { return [] }
        return (model.searchHits[entry.id]?.hits.prefix(AppModel.searchHitsShown) ?? []).map { hit in
            let place = String(localized: "Jump to \(Timecode.format(hit.seconds))")
            return MenuActionItem(id: "hit\(hit.segmentIndex)", title: Text(verbatim: "\(place), \(hit.snippet)"), perform: { openHit(hit) })
        }
    }
}
