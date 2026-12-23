import Foundation
import ParolaCore

struct PendingFolderDelete: Equatable {
    let id: UUID
    let name: String
    let transcripts: Int
    let hasSubfolders: Bool
}

extension PendingFolderDelete {
    var title: String {
        hasSubfolders
            ? String(localized: "Delete “\(name)” and its subfolders?")
            : String(localized: "Delete “\(name)”?")
    }

    var message: String {
        switch (hasSubfolders, transcripts) {
        case (true, 1): String(localized: "The transcript in them stays in your Library.")
        case (true, _): String(localized: "The \(transcripts) transcripts in them stay in your Library.")
        case (false, 1): String(localized: "Its transcript stays in your Library.")
        case (false, _): String(localized: "Its \(transcripts) transcripts stay in your Library.")
        }
    }
}

struct FolderAlert: Equatable, Identifiable {
    let id = UUID()
    let title: String
    let message: String

    static func nameTaken(_ name: String) -> FolderAlert {
        FolderAlert(
            title: String(localized: "The name “\(name)” is already taken."),
            message: String(localized: "Choose a different name.")
        )
    }

    static func alreadyThere(_ name: String, under parent: String?) -> FolderAlert {
        FolderAlert(
            title: parent.map { String(localized: "“\($0)” already has a folder named “\(name)”.") }
                ?? String(localized: "There is already a folder named “\(name)” at the top level."),
            message: String(localized: "Rename one of them first.")
        )
    }
}

/// What a folder menu's New Folder… files into the folder once the user has named it.
enum NewFolderPurpose: Equatable {
    /// File ▸ New Folder and the command palette: an empty top-level folder.
    case folder
    /// New Subfolder: an empty folder inside this one, which the sidebar has no row to name it in.
    case subfolder(UUID)
    case entries([LibraryEntry.ID])
    case batchJobs(Set<BatchJob.ID>)
    case queueDefault
}

struct NewFolderPrompt: Identifiable, Equatable {
    let id = UUID()
    let purpose: NewFolderPurpose

    var parentID: UUID? {
        if case .subfolder(let parent) = purpose { return parent }
        return nil
    }
}

/// Edit Folder…: the name, colour and symbol of one folder.
struct FolderEditPrompt: Identifiable, Equatable {
    let id: UUID
}

extension AppModel {
    // MARK: - Reading

    var folderPage: LibraryFolder? { folderFilter.flatMap { libraryFolders.folder(id: $0) } }

    /// The folder the page lists the transcripts of, nil when the page isn't a folder's; its subfolders show as cards.
    var folderScope: Set<UUID>? {
        guard let id = folderFilter, libraryFolders.contains(id) else { return nil }
        return [id]
    }

    /// The Library's folder shelf, in order: pinned first, then by last use.
    var folderShelf: [LibraryFolder] { libraryFolders.shelf(summaries: folderSummaries) }

    /// "Clients › Acme", for tooltips, the Back link and the inspector.
    func folderPathName(_ id: UUID?) -> String? {
        id.flatMap { libraryFolders.pathComponents(of: $0) }?.joined(separator: " › ")
    }

    func folderPathName(of entry: LibraryEntry) -> String? {
        folderPathName(libraryFolders.folderID(of: entry))
    }

    func folderBadge(of entry: LibraryEntry) -> LibraryFolderBadge? {
        guard let id = libraryFolders.folderID(of: entry), let folder = libraryFolders.folder(id: id) else { return nil }
        return LibraryFolderBadge(
            id: id, name: folder.name, path: folderPathName(id) ?? folder.name, color: folder.color, symbol: folder.symbol
        )
    }

    func folderLeafName(of entry: LibraryEntry) -> String? {
        libraryFolders.folderID(of: entry).flatMap { libraryFolders.folder(id: $0)?.name }
    }

    func rebuildFolderCounts() {
        guard !libraryFolders.isEmpty || !folderCounts.isEmpty else { return }
        let summaries = libraryFolders.summaries(for: libraryEntries)
        if summaries != folderSummaries { folderSummaries = summaries }
        let counts = summaries.mapValues(\.count)
        if counts != folderCounts { folderCounts = counts }
    }

    // MARK: - Keeping the list in step with the file

    func applyFolderTree(_ tree: LibraryFolderTree) {
        guard tree != libraryFolders else { return }
        libraryFolders = tree
        rebuildFolderCounts()
        invalidateVocabulary()
        if let id = folderFilter, !tree.contains(id) { folderFilter = nil }
        if let id = renamingFolderID, !tree.contains(id) { renamingFolderID = nil }
        if let editor = folderEditor, !tree.contains(editor.id) { folderEditor = nil }
    }

    func reloadFolders() async {
        await folderStore.reloadIfChangedElsewhere()
        applyFolderTree(await folderStore.tree)
    }

    @discardableResult
    func reloadFoldersIfChangedElsewhere() -> Task<Void, Never> {
        Task { [weak self, folderStore] in
            guard await folderStore.reloadIfChangedElsewhere() else { return }
            self?.applyFolderTree(await folderStore.tree)
        }
    }

    func noteFolderFailure(_ action: String, _ error: Error) {
        if case LibraryFolderStore.StoreError.nameTaken(let name) = error {
            folderAlert = .nameTaken(name)
        } else {
            noteLibraryFailure(action, error)
        }
    }

    /// Folder edits run one after another, so a quick undo and redo can't reach the file out of order.
    @discardableResult
    private func enqueueFolderWork<T: Sendable>(_ body: @escaping @MainActor @Sendable (AppModel) async -> T) -> Task<T, Never> {
        let previous = folderWork
        let task = Task { @MainActor [self] in
            await previous?.value
            return await body(self)
        }
        folderWork = Task { _ = await task.value }
        return task
    }

    func settleFolderWork() async {
        await folderWork?.value
    }

    // MARK: - New folder

    @discardableResult
    func newFolder(named name: String? = nil, in parentID: UUID? = nil, editing: Bool = true) -> Task<LibraryFolder?, Never> {
        enqueueFolderWork { model in
            do {
                let folder = try await model.folderStore.create(
                    named: name ?? String(localized: "New Folder"), in: parentID, uniquing: name == nil
                )
                model.applyFolderTree(await model.folderStore.tree)
                model.registerUndoStep(actionName: String(localized: "New Folder")) { model in
                    model.removeFolders(folder.id, actionName: String(localized: "New Folder"))
                }
                if editing { model.beginFolderRename(folder.id) }
                return folder
            } catch {
                model.noteFolderFailure(String(localized: "Couldn't create the folder"), error)
                return nil
            }
        }
    }

    // MARK: - New Folder… from a folder menu

    /// The name comes first: a menu's New Folder… asks for it, so no folder is left behind called "New Folder".
    func askForNewFolder(_ purpose: NewFolderPurpose) {
        newFolderPrompt = NewFolderPrompt(purpose: purpose)
    }

    func cancelNewFolderPrompt(_ prompt: NewFolderPrompt) {
        if newFolderPrompt?.id == prompt.id { newFolderPrompt = nil }
    }

    /// Why the prompt can't take this name, nil when it can or while the field is still empty.
    func newFolderNameClash(_ name: String, under parentID: UUID? = nil) -> String? {
        let cleaned = LibraryFolder.cleanedName(name)
        guard !cleaned.isEmpty, libraryFolders.isNameTaken(cleaned, under: parentID) else { return nil }
        if let parent = parentID.flatMap({ libraryFolders.folder(id: $0) }) {
            return String(localized: "“\(parent.name)” already has a folder named “\(cleaned)”.")
        }
        return String(localized: "There is already a folder named “\(cleaned)” at the top level.")
    }

    /// Makes the folder and files what the prompt was opened for into it; false keeps the prompt open.
    @discardableResult
    func createPromptedFolder(named name: String, for prompt: NewFolderPrompt) -> Bool {
        let cleaned = LibraryFolder.cleanedName(name)
        guard newFolderPrompt?.id == prompt.id, !cleaned.isEmpty, newFolderNameClash(cleaned, under: prompt.parentID) == nil else {
            return false
        }
        newFolderPrompt = nil
        switch prompt.purpose {
        case .folder: newFolder(named: cleaned, editing: false)
        case .subfolder(let parent): newFolder(named: cleaned, in: parent, editing: false)
        case .entries(let ids): fileEntriesInNewFolder(ids, named: cleaned)
        case .batchJobs(let ids): newFolderForBatchJobs(ids, named: cleaned)
        case .queueDefault: newFolderForQueueDefault(named: cleaned)
        }
        return true
    }

    /// Creates a top-level folder and files the rows into it, as one undo step.
    @discardableResult
    func fileEntriesInNewFolder(_ ids: [LibraryEntry.ID], named name: String) -> Task<Void, Never> {
        let previous = knownValues(of: ids) { $0.folderID }
        return enqueueFolderWork { model in
            do {
                let folder = try await model.folderStore.create(named: name)
                model.applyFolderTree(await model.folderStore.tree)
                let filed = Dictionary(uniqueKeysWithValues: previous.keys.map { ($0, Optional(folder.id)) })
                let actionName = String(localized: "Move to Folder")
                // Taking the folder away unfiles what it holds, so it goes before the rows go back where they were.
                model.registerUndoStep(actionName: actionName) { model in
                    model.removeFolders(folder.id, actionName: actionName)
                    model.applyFolderFilings(previous, replacing: filed, actionName: actionName)
                }
                model.applyFolderFilings(filed, replacing: previous, actionName: nil)
            } catch {
                model.noteFolderFailure(String(localized: "Couldn't create the folder"), error)
            }
        }
    }

    /// The sidebar lists the top level only, so a subfolder is renamed in its edit sheet.
    func beginFolderRename(_ id: UUID) {
        guard let folder = libraryFolders.folder(id: id) else { return }
        guard folder.parentID == nil else {
            editFolder(id)
            return
        }
        mainSidebar.userSet(.all)
        renamingFolderID = id
    }

    func editFolder(_ id: UUID) {
        guard libraryFolders.contains(id) else { return }
        folderEditor = FolderEditPrompt(id: id)
    }

    /// The edit sheet's Done: false keeps it open, when a sibling already has the name.
    @discardableResult
    func applyFolderEdit(
        _ id: UUID, name: String, color: FolderStyleChange<LibraryTint?> = .keep, symbol: FolderStyleChange<String?> = .keep
    ) -> Bool {
        guard let folder = libraryFolders.folder(id: id) else {
            folderEditor = nil
            return true
        }
        guard folderNameClash(name, renaming: id) == nil else { return false }
        let newColor = color.resolved(keeping: folder.color) { $0?.rawValue }
        let newSymbol = symbol.resolved(keeping: folder.symbol) { $0 == FolderSymbol.plain ? nil : $0 }
        let restyles = folder.color != newColor || folder.symbol != newSymbol
        if restyles {
            applyFolderRestyle(id, from: (folder.color, folder.symbol), to: (newColor, newSymbol))
        }
        guard renameFolder(id, to: name, undoName: restyles ? String(localized: "Edit Folder") : nil) else { return false }
        if folderEditor?.id == id { folderEditor = nil }
        return true
    }

    /// Why the edit sheet can't take this name, nil when it can; an empty name keeps the old one.
    func folderNameClash(_ name: String, renaming id: UUID) -> String? {
        guard let folder = libraryFolders.folder(id: id) else { return nil }
        let cleaned = LibraryFolder.cleanedName(name)
        guard !cleaned.isEmpty, libraryFolders.isNameTaken(cleaned, under: folder.parentID, excluding: id) else { return nil }
        if let parent = folder.parentID.flatMap({ libraryFolders.folder(id: $0) }) {
            return String(localized: "“\(parent.name)” already has a folder named “\(cleaned)”.")
        }
        return String(localized: "There is already a folder named “\(cleaned)” at the top level.")
    }

    private func applyFolderRestyle(_ id: UUID, from old: (String?, String?), to new: (String?, String?)) {
        let actionName = String(localized: "Edit Folder")
        registerUndoStep(actionName: actionName) { $0.applyFolderRestyle(id, from: new, to: old) }
        enqueueFolderWork { model in
            do {
                try await model.folderStore.restyle(id, color: new.0, symbol: new.1)
            } catch {
                model.noteFolderFailure(String(localized: "Couldn't change the folder"), error)
            }
            model.applyFolderTree(await model.folderStore.tree)
        }
    }

    // MARK: - Pin

    func setFolderPinned(_ id: UUID, _ pinned: Bool) {
        guard let folder = libraryFolders.folder(id: id), folder.isPinned != pinned else { return }
        setFolderPinned(id, pinned, at: Date(), restoring: folder.pinnedAt)
    }

    private func setFolderPinned(_ id: UUID, _ pinned: Bool, at date: Date, restoring previous: Date?) {
        let actionName = pinned ? String(localized: "Pin Folder") : String(localized: "Unpin Folder")
        registerUndoStep(actionName: actionName) { model in
            guard let folder = model.libraryFolders.folder(id: id), folder.isPinned == pinned else { return }
            model.setFolderPinned(id, !pinned, at: previous ?? Date(), restoring: folder.pinnedAt)
        }
        enqueueFolderWork { model in
            do {
                try await model.folderStore.setPinned(id, pinned, at: date)
            } catch {
                model.noteFolderFailure(String(localized: "Couldn't pin the folder"), error)
            }
            model.applyFolderTree(await model.folderStore.tree)
        }
    }

    // MARK: - Rename and move

    @discardableResult
    func renameFolder(_ id: UUID, to name: String, undoName: String? = nil) -> Bool {
        guard let folder = libraryFolders.folder(id: id) else { return false }
        let cleaned = LibraryFolder.cleanedName(name)
        guard !cleaned.isEmpty, cleaned != folder.name else { return true }
        if libraryFolders.isNameTaken(cleaned, under: folder.parentID, excluding: id) {
            folderAlert = .nameTaken(cleaned)
            return false
        }
        applyFolderRename(id, from: folder.name, to: cleaned, actionName: undoName ?? String(localized: "Rename Folder"))
        return true
    }

    private func applyFolderRename(_ id: UUID, from old: String, to new: String, actionName: String) {
        registerUndoStep(actionName: actionName) { $0.applyFolderRename(id, from: new, to: old, actionName: actionName) }
        enqueueFolderWork { model in
            do {
                try await model.folderStore.rename(id, to: new)
            } catch {
                model.noteFolderFailure(String(localized: "Couldn't rename the folder"), error)
            }
            model.applyFolderTree(await model.folderStore.tree)
        }
    }

    /// False when the move is refused: onto the folder itself or a descendant, or onto a parent that already has that name.
    @discardableResult
    func moveFolder(_ id: UUID, to parentID: UUID?) -> Bool {
        guard let folder = libraryFolders.folder(id: id) else { return false }
        guard folder.parentID != parentID else { return true }
        if let parentID {
            guard libraryFolders.contains(parentID), !libraryFolders.subtree(of: id).contains(parentID) else { return false }
        }
        if libraryFolders.isNameTaken(folder.name, under: parentID) {
            folderAlert = .alreadyThere(folder.name, under: parentID.flatMap { libraryFolders.folder(id: $0)?.name })
            return false
        }
        applyFolderMove(id, from: folder.parentID, to: parentID)
        return true
    }

    private func applyFolderMove(_ id: UUID, from old: UUID?, to new: UUID?) {
        let actionName = String(localized: "Move Folder")
        registerUndoStep(actionName: actionName) { $0.applyFolderMove(id, from: new, to: old) }
        enqueueFolderWork { model in
            do {
                try await model.folderStore.move(id, to: new)
            } catch {
                model.noteFolderFailure(String(localized: "Couldn't move the folder"), error)
            }
            model.applyFolderTree(await model.folderStore.tree)
        }
    }

    // MARK: - Delete

    func requestDeleteFolder(_ id: UUID) {
        guard let folder = libraryFolders.folder(id: id) else { return }
        let count = folderCounts[id] ?? 0
        guard count > 0 else {
            deleteFolder(id)
            return
        }
        pendingFolderDelete = PendingFolderDelete(
            id: id, name: folder.name, transcripts: count, hasSubfolders: !libraryFolders.children(of: id).isEmpty
        )
    }

    func confirmFolderDelete() {
        guard let pending = pendingFolderDelete else { return }
        pendingFolderDelete = nil
        deleteFolder(pending.id)
    }

    func cancelFolderDelete() {
        pendingFolderDelete = nil
    }

    func deleteFolder(_ id: UUID) {
        removeFolders(id, actionName: String(localized: "Delete Folder"))
    }

    /// Takes the folder and its subfolders out of the list and unfiles what they held; the undo puts both back.
    /// Every transcript stays, in the library and in Recently Deleted.
    func removeFolders(_ id: UUID, actionName: String) {
        let subtree = libraryFolders.subtree(of: id)
        guard !subtree.isEmpty else { return }
        let records = libraryFolders.folders.filter { subtree.contains($0.id) }
        var held: [LibraryEntry.ID: UUID] = [:]
        for entry in libraryEntries + deletedEntries {
            if let folder = entry.folderID, subtree.contains(folder) { held[entry.id] = folder }
        }
        registerUndoStep(actionName: actionName) { $0.reinstateFolders(records, filings: held, actionName: actionName) }
        releaseQueueFolders(in: subtree)
        enqueueFolderWork { model in
            do {
                try await model.folderStore.delete(id)
                model.applyFolderTree(await model.folderStore.tree)
                if !held.isEmpty { try await model.library.setFolder(nil, for: Array(held.keys)) }
            } catch {
                model.noteFolderFailure(String(localized: "Couldn't delete the folder"), error)
            }
            await model.refreshLibraryAndWait()
        }
    }

    func reinstateFolders(_ records: [LibraryFolder], filings: [LibraryEntry.ID: UUID], actionName: String) {
        let ids = Set(records.map(\.id))
        if let root = records.first(where: { $0.parentID.map(ids.contains) != true }) {
            registerUndoStep(actionName: actionName) { $0.removeFolders(root.id, actionName: actionName) }
        }
        enqueueFolderWork { model in
            do {
                try await model.folderStore.restore(records)
                model.applyFolderTree(await model.folderStore.tree)
                for (folder, entryIDs) in Dictionary(grouping: filings.keys, by: { filings[$0]! }) {
                    try await model.library.setFolder(folder, for: entryIDs)
                }
            } catch {
                model.noteFolderFailure(String(localized: "Couldn't restore the folder"), error)
            }
            await model.refreshLibraryAndWait()
        }
    }

    // MARK: - Filing

    func fileEntries(_ ids: [LibraryEntry.ID], in folderID: UUID?) {
        let target = libraryFolders.resolved(folderID)
        if folderID != nil, target == nil { return }
        let old = knownValues(of: ids) { $0.folderID }
        let new = Dictionary(ids.map { ($0, target) }) { first, _ in first }
        let actionName = target == nil ? String(localized: "Remove from Folder") : String(localized: "Move to Folder")
        applyFolderFilings(new, replacing: old, actionName: actionName)
    }

    /// Both values travel with the step, so undo and redo never read a cache a refresh is about to replace.
    /// A nil `actionName` writes without registering a step, for a caller that registers its own.
    func applyFolderFilings(_ new: [LibraryEntry.ID: UUID?], replacing old: [LibraryEntry.ID: UUID?], actionName: String?) {
        if let actionName, old.contains(where: { new[$0.key] != $0.value }) {
            registerUndoStep(actionName: actionName) { $0.applyFolderFilings(old, replacing: new, actionName: actionName) }
        }
        enqueueFolderWork { model in
            for (folder, ids) in Dictionary(grouping: new.keys, by: { new[$0] ?? nil }) {
                do {
                    try await model.library.setFolder(folder, for: ids)
                } catch {
                    model.noteLibraryFailure(String(localized: "Couldn't move"), error)
                }
            }
            await model.refreshLibraryAndWait()
        }
    }

    // MARK: - Where new transcripts land

    /// The folder an action taken in the main window files into: the page's folder, or the one a transcript was opened from.
    var windowIntakeFolder: UUID? {
        guard route == .transcript else { return nil }
        return libraryFolders.resolved(folderFilter)
    }

    /// `windowIntakeFolder` for a File menu item, which only means the main window while it is the key one.
    var menuIntakeFolder: UUID? { mainWindowIsKey ? windowIntakeFolder : nil }

    nonisolated static func intakeKey(_ url: URL) -> String {
        url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
    }

    /// Records where each item should land, or forgets an earlier answer when there is none, so the same file taken in again elsewhere isn't misfiled.
    func noteIntake(_ urls: [URL], folder: UUID?) {
        for url in urls {
            intakeFolders[Self.intakeKey(url)] = folder.flatMap { libraryFolders.resolved($0) }
        }
    }

    func noteIntake(link: String, folder: UUID?) {
        intakeFolders[link] = folder.flatMap { libraryFolders.resolved($0) }
    }

    /// The answer for an item whose run is landing, forgotten as it is read.
    func takeIntakeFolder(_ key: String) -> UUID? {
        intakeFolders.removeValue(forKey: key)
    }

    func takeIntakeFolder(for url: URL) -> UUID? {
        takeIntakeFolder(Self.intakeKey(url))
    }

    /// A failed run keeps its folder with the failure, so Retry files where the first try would have; the table forgets it.
    func setAsideIntakeFolder(_ key: String) {
        failedIntake = intakeFolders.removeValue(forKey: key).map { (key, $0) }
    }

    func restoreFailedIntakeFolder(for key: String?) {
        guard let failedIntake, failedIntake.key == key else { return }
        self.failedIntake = nil
        intakeFolders[failedIntake.key] = failedIntake.folder
    }

    /// Work the user stopped never lands, so its folders go; what still waits in line keeps its own.
    func forgetIntakeFoldersOfStoppedWork() {
        let waiting = Set(deferredArrivals.map(Self.intakeKey) + deferredLinks.map(\.address))
        intakeFolders = intakeFolders.filter { waiting.contains($0.key) }
    }

    /// A link is addressed by what the user gave, then by the address the run keeps.
    func moveIntake(from raw: String, to key: String) {
        guard raw != key, let folder = intakeFolders.removeValue(forKey: raw) else { return }
        intakeFolders[key] = folder
    }

    // MARK: - Queue

    /// Where an item added to the Queue lands when its intake names no folder.
    var queueDefaultFolder: UUID? { libraryFolders.resolved(settings.queueSaveToFolder) }

    /// A waiting or running row lands in the folder it shows, so this is the whole change; a finished row's entry is already filed.
    func setBatchJobsFolder(_ ids: Set<BatchJob.ID>, to folderID: UUID?) {
        let target = libraryFolders.resolved(folderID)
        if folderID != nil, target == nil { return }
        for id in ids where batchJobCanChangeFolder(id) {
            mutateBatchJob(id) { $0.folderID = target }
        }
        saveBatchQueueSnapshot()
    }

    func batchJobCanChangeFolder(_ id: BatchJob.ID) -> Bool {
        guard let status = batchJobs.first(where: { $0.id == id })?.status else { return false }
        return BatchJob.canChangeFolder(status: status, isRerun: batchReruns[id] != nil)
    }

    func newFolderForBatchJobs(_ ids: Set<BatchJob.ID>, named name: String) {
        Task { [weak self] in
            guard let self, let folder = await self.newFolder(named: name, editing: false).value else { return }
            self.setBatchJobsFolder(ids, to: folder.id)
        }
    }

    func newFolderForQueueDefault(named name: String) {
        Task { [weak self] in
            guard let self, let folder = await self.newFolder(named: name, editing: false).value else { return }
            self.settings.queueSaveToFolder = folder.id
        }
    }

    private func releaseQueueFolders(in subtree: Set<UUID>) {
        for index in batchJobs.indices where batchJobs[index].folderID.map(subtree.contains) == true {
            batchJobs[index].folderID = nil
        }
        saveBatchQueueSnapshot()
        if let chosen = settings.queueSaveToFolder, subtree.contains(chosen) { settings.queueSaveToFolder = nil }
    }

    // MARK: - Browsing

    func browseFolder(_ id: UUID) {
        guard libraryFolders.contains(id) else { return }
        leaveFailedPhase()
        leaveLabelPage()
        libraryFilter = nil
        personFilter = nil
        folderFilter = id
        showList()
    }
}

extension BatchJob {
    static func canChangeFolder(status: Status, isRerun: Bool) -> Bool {
        !isRerun && (status == .pending || status == .transcribing || status == .failed)
    }
}

/// What an edit does to a stored look: leave it as it is, or set it to a value (nil for none).
enum FolderStyleChange<Value> {
    case keep
    case set(Value)

    func resolved<Stored>(keeping stored: Stored?, _ convert: (Value) -> Stored?) -> Stored? {
        switch self {
        case .keep: stored
        case .set(let value): convert(value)
        }
    }
}
