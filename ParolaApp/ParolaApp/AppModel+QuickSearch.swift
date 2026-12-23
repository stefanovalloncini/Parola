import AppKit
import Foundation
import ParolaCore

/// Asks the Library page to select an entry and scroll to it; the serial lets the same entry be asked twice.
struct LibraryReveal: Equatable {
    let entryID: LibraryEntry.ID
    let serial: Int
    let requestedAt = Date()
}

extension AppModel {

    // MARK: - ⌘K

    /// The window ⌘K was pressed in: a viewer that has the keys, else the main window.
    var quickSearchHost: PaletteModel.Host {
        keyViewerEntryIDs.sorted().first.map(PaletteModel.Host.entry) ?? .main
    }

    func toggleQuickSearch() {
        let host = quickSearchHost
        if quickSearch.host == host {
            quickSearch.dismiss()
            return
        }
        guard !introduction.isPresented else { return }
        if host == .main, mode != .test {
            guard mainWindow?.attachedSheet == nil else { return }
            if let key = NSApp.keyWindow, key !== mainWindow, key.sheetParent == nil, !(key is NSPanel) { bringMainWindowForward() }
        }
        quickSearch.present(in: host)
    }

    // MARK: - Opening what the palette found

    func openFromQuickSearch(_ id: LibraryEntry.ID, hit: LibrarySearchHit?, how: PaletteOpening) {
        switch how {
        case .reveal: revealInLibrary(id)
        case .newWindow: openRecordingInEntryWindow(id, at: hit)
        case .here: settings.openEntriesInNewWindow ? openRecordingInEntryWindow(id, at: hit) : openRecordingInMainWindow(id, at: hit)
        }
    }

    private func openRecordingInEntryWindow(_ id: LibraryEntry.ID, at hit: LibrarySearchHit?) {
        guard openEntryWindow(id) else {
            openRecordingInMainWindow(id, at: hit)
            return
        }
        if let hit { entryWindowSession(for: id).open(at: hit) }
    }

    private func openRecordingInMainWindow(_ id: LibraryEntry.ID, at hit: LibrarySearchHit?) {
        bringMainWindowForward()
        let opening = loadEntry(id)
        guard let hit else { return }
        Task { [weak self] in
            guard (try? await opening.value) != nil else { return }
            self?.revealInTranscript(
                hit.word, at: .init(seconds: hit.seconds, segmentIndex: hit.segmentIndex, textOffset: hit.textOffset)
            )
        }
    }

    func exportFromQuickSearch(_ id: LibraryEntry.ID) {
        bringMainWindowForward()
        let opening = loadEntry(id)
        Task { [weak self] in
            guard (try? await opening.value) != nil else { return }
            self?.openExportSheet()
        }
    }

    /// The Library page with every filter off, the entry selected and scrolled into view.
    func revealInLibrary(_ id: LibraryEntry.ID) {
        bringMainWindowForward()
        goHome()
        languageFilter = nil
        dateRangeFilter = .all
        selectInList(id)
    }

    /// The next list that holds the entry selects it, scrolls to it and takes the keyboard.
    func selectInList(_ id: LibraryEntry.ID) {
        libraryRevealSerial &+= 1
        libraryReveal = LibraryReveal(entryID: id, serial: libraryRevealSerial)
    }

    func browsePerson(named name: String) {
        let key = LibraryFolder.normalizedName(name)
        guard let person = peopleController.people.first(where: { LibraryFolder.normalizedName($0.name) == key }) else { return }
        bringMainWindowForward()
        browsePerson(person.id)
    }

    /// A folder token holds the name when it is unique and its path when it is not.
    func browseFolder(named value: String) {
        let folder: LibraryFolder?
        if value.contains("/") {
            if case .found(let found) = libraryFolders.folder(atPath: value) { folder = found } else { folder = nil }
        } else {
            let key = LibraryFolder.normalizedName(value)
            folder = libraryFolders.folders.first { LibraryFolder.normalizedName($0.name) == key }
        }
        guard let folder else { return }
        bringMainWindowForward()
        browseFolder(folder.id)
    }

    func browseLabel(_ name: String) {
        bringMainWindowForward()
        goHome()
        languageFilter = nil
        dateRangeFilter = .all
        labels.labelFilter = name
    }

    /// The Library's results page, with the query in the toolbar's field.
    func showAllResults(query: String) {
        bringMainWindowForward()
        leaveFailedPhase()
        search(SearchTokenInput.finished(query))
    }
}

extension AppModel: PaletteBackend {
    private var searchContext: LibrarySearchContext {
        LibrarySearchContext(people: peopleController.people, folders: libraryFolders)
    }

    func answer(for query: String) async -> PaletteAnswer {
        let results = await library.results(for: query, context: searchContext, hitLimit: 3, detailLimit: 20, facetLimit: 8)
        return PaletteAnswer(results)
    }

    func completions(forToken token: String, prefix: String) async -> [LibrarySearchSuggestion] {
        await library.completions(forToken: token, prefix: prefix, context: searchContext, limit: 8)
    }

    func entryInfo(_ id: String) -> PaletteEntryInfo? {
        libraryEntry(id: id).map(info)
    }

    func recentEntries(limit: Int) -> [PaletteEntryInfo] {
        libraryEntries.sorted { $0.createdAt > $1.createdAt }.prefix(limit).map(info)
    }

    func commands() -> [AppCommand] {
        CommandRegistry.commands(for: self)
    }

    func open(_ target: PaletteTarget, how: PaletteOpening, query: String) {
        switch target {
        case .recording(let id): openFromQuickSearch(id, hit: nil, how: how)
        case .hit(let id, let hit): openFromQuickSearch(id, hit: hit, how: how)
        case .exportRecording(let id): exportFromQuickSearch(id)
        case .person(let name): browsePerson(named: name)
        case .folder(let value): browseFolder(named: value)
        case .label(let name): browseLabel(name)
        case .allResults(let text): showAllResults(query: text)
        }
    }

    private func info(_ entry: LibraryEntry) -> PaletteEntryInfo {
        let meta = [LibraryRowFormat.when(entry.createdAt, under: nil), LibraryRowFormat.duration(entry.durationSeconds)]
            .compactMap { $0 }
            .joined(separator: " · ")
        return PaletteEntryInfo(id: entry.id, title: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: settings.showAITitles), meta: meta, symbol: EntrySourceKind(entry: entry).symbol)
    }
}
