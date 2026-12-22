import Foundation

/// Keeps the library's folder list in `<library>/.folders/folders.json`. The app owns it and edits it;
/// the CLI and MCP server read it.
public actor LibraryFolderStore {
    public enum StoreError: Error, LocalizedError, Equatable {
        case emptyName
        case nameTaken(String)
        case wouldNestIntoItself
        case notFound(UUID)
        case newerVersion
        case readOnly

        public var errorDescription: String? {
            switch self {
            case .emptyName: return "A folder needs a name."
            case .nameTaken(let name): return "A folder named “\(name)” is already there."
            case .wouldNestIntoItself: return "A folder can't go inside itself."
            case .notFound: return "That folder no longer exists."
            case .newerVersion: return "These folders were made by a newer version of Parola."
            case .readOnly: return "Only the Parola app changes folders."
            }
        }
    }

    public static let currentVersion = 1

    private let role: LibraryStore.Role
    private let file: LibraryListFile<LibraryFolder>
    private var stamp: LibraryListFile<LibraryFolder>.Stamp
    private var newerThanKnown: Bool

    public private(set) var tree: LibraryFolderTree
    /// What the file held when the store was built, for a caller that needs a list before its first `await`.
    public nonisolated let initialTree: LibraryFolderTree

    public var isReadOnly: Bool { role == .reader || newerThanKnown }

    public init(libraryURL: URL, role: LibraryStore.Role = .owner) {
        self.role = role
        file = LibraryListFile(libraryURL: libraryURL, version: Self.currentVersion)
        if role == .owner { file.createDirectory() }
        let loaded = file.load(movingUnreadableAside: role == .owner)
        tree = LibraryFolderTree(folders: loaded.items)
        stamp = loaded.stamp
        newerThanKnown = loaded.isNewer
        initialTree = tree
    }

    /// Picks up another process's write. True when the list changed.
    @discardableResult
    public func reloadIfChangedElsewhere() -> Bool {
        guard file.stamp() != stamp else { return false }
        let previous = tree
        let wasReadOnly = newerThanKnown
        take(file.load(movingUnreadableAside: role == .owner))
        return tree != previous || newerThanKnown != wasReadOnly
    }

    @discardableResult
    public func create(named name: String, in parentID: UUID? = nil, uniquing: Bool = false) throws -> LibraryFolder {
        let cleaned = LibraryFolder.cleanedName(name)
        guard !cleaned.isEmpty else { throw StoreError.emptyName }
        return try edit { list in
            let tree = LibraryFolderTree(folders: list)
            if let parentID, !tree.contains(parentID) { throw StoreError.notFound(parentID) }
            let siblings = Set(tree.children(of: parentID).map { LibraryFolder.normalizedName($0.name) })
            let finalName = try Self.available(cleaned, among: siblings, uniquing: uniquing)
            let folder = LibraryFolder(
                name: finalName,
                parentID: parentID,
                createdAt: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
            )
            return (tree.folders + [folder], folder)
        }
    }

    /// An empty name leaves the folder as it is. A name a sibling already has throws.
    @discardableResult
    public func rename(_ id: UUID, to name: String) throws -> LibraryFolder {
        let cleaned = LibraryFolder.cleanedName(name)
        return try edit { list in
            let tree = LibraryFolderTree(folders: list)
            guard var folder = tree.folder(id: id) else { throw StoreError.notFound(id) }
            guard !cleaned.isEmpty, cleaned != folder.name else { return (nil, folder) }
            let taken = Set(tree.children(of: folder.parentID).filter { $0.id != id }
                .map { LibraryFolder.normalizedName($0.name) })
            guard !taken.contains(LibraryFolder.normalizedName(cleaned)) else { throw StoreError.nameTaken(cleaned) }
            folder.name = cleaned
            return (Self.replacing(folder, in: tree.folders), folder)
        }
    }

    /// Sets both together, so the edit sheet's one Done writes one change; nil clears either.
    @discardableResult
    public func restyle(_ id: UUID, color: String?, symbol: String?) throws -> LibraryFolder {
        try edit { list in
            let tree = LibraryFolderTree(folders: list)
            guard var folder = tree.folder(id: id) else { throw StoreError.notFound(id) }
            guard folder.color != color || folder.symbol != symbol else { return (nil, folder) }
            folder.color = color
            folder.symbol = symbol
            return (Self.replacing(folder, in: tree.folders), folder)
        }
    }

    /// Pinning an already pinned folder keeps its first pin date, so it keeps its place on the shelf.
    @discardableResult
    public func setPinned(_ id: UUID, _ pinned: Bool, at date: Date = Date()) throws -> LibraryFolder {
        try edit { list in
            let tree = LibraryFolderTree(folders: list)
            guard var folder = tree.folder(id: id) else { throw StoreError.notFound(id) }
            guard folder.isPinned != pinned else { return (nil, folder) }
            folder.pinnedAt = pinned ? Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)) : nil
            return (Self.replacing(folder, in: tree.folders), folder)
        }
    }

    /// `parentID` nil moves the folder to the top level. A move onto itself or a descendant throws.
    @discardableResult
    public func move(_ id: UUID, to parentID: UUID?) throws -> LibraryFolder {
        try edit { list in
            let tree = LibraryFolderTree(folders: list)
            guard var folder = tree.folder(id: id) else { throw StoreError.notFound(id) }
            if let parentID {
                guard tree.contains(parentID) else { throw StoreError.notFound(parentID) }
                guard !tree.subtree(of: id).contains(parentID) else { throw StoreError.wouldNestIntoItself }
            }
            guard folder.parentID != parentID else { return (nil, folder) }
            let taken = Set(tree.children(of: parentID).map { LibraryFolder.normalizedName($0.name) })
            guard !taken.contains(LibraryFolder.normalizedName(folder.name)) else { throw StoreError.nameTaken(folder.name) }
            folder.parentID = parentID
            return (Self.replacing(folder, in: tree.folders), folder)
        }
    }

    /// Removes the folder and its subfolders and returns the removed records, for an undo to restore.
    @discardableResult
    public func delete(_ id: UUID) throws -> [LibraryFolder] {
        try edit { list in
            let tree = LibraryFolderTree(folders: list)
            guard tree.contains(id) else { throw StoreError.notFound(id) }
            let doomed = tree.subtree(of: id)
            return (tree.folders.filter { !doomed.contains($0.id) }, tree.folders.filter { doomed.contains($0.id) })
        }
    }

    /// Puts records back under their own IDs. A name a sibling has gained since gets " 2" and up, and a
    /// record whose parent is gone goes to the top level, so a restore never fails.
    @discardableResult
    public func restore(_ records: [LibraryFolder]) throws -> [LibraryFolder] {
        try edit { list in
            let current = LibraryFolderTree(folders: list)
            let incomingIDs = Set(records.map(\.id)).subtracting(current.folders.map(\.id))
            guard !incomingIDs.isEmpty else { return (nil, []) }
            var incoming = Dictionary(records.filter { incomingIDs.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let merged = LibraryFolderTree(folders: current.folders + records.filter { incomingIDs.contains($0.id) })
            var result: [LibraryFolder] = []
            var restored: [LibraryFolder] = []
            var level: [UUID?] = [nil]
            var visited = Set<UUID>()
            while !level.isEmpty {
                var next: [UUID?] = []
                for parent in level {
                    var names: Set<String> = []
                    let children = merged.children(of: parent)
                    for child in children where incoming[child.id] == nil {
                        names.insert(LibraryFolder.normalizedName(child.name))
                        result.append(child)
                    }
                    for child in children where incoming[child.id] != nil {
                        var folder = child
                        folder.name = try Self.available(child.name, among: names, uniquing: true)
                        names.insert(LibraryFolder.normalizedName(folder.name))
                        result.append(folder)
                        restored.append(folder)
                        incoming[child.id] = nil
                    }
                    for child in children where visited.insert(child.id).inserted { next.append(child.id) }
                }
                level = next
            }
            return (result, restored)
        }
    }

    private static func available(_ name: String, among taken: Set<String>, uniquing: Bool) throws -> String {
        guard taken.contains(LibraryFolder.normalizedName(name)) else { return name }
        guard uniquing else { throw StoreError.nameTaken(name) }
        var suffix = 2
        while taken.contains(LibraryFolder.normalizedName("\(name) \(suffix)")) { suffix += 1 }
        return "\(name) \(suffix)"
    }

    private static func replacing(_ folder: LibraryFolder, in list: [LibraryFolder]) -> [LibraryFolder] {
        list.map { $0.id == folder.id ? folder : $0 }
    }

    /// `change` returns the list to write (nil for no change) and the result.
    private func edit<T>(_ change: ([LibraryFolder]) throws -> ([LibraryFolder]?, T)) throws -> T {
        guard role == .owner else { throw StoreError.readOnly }
        let (loaded, result) = try file.edit(change)
        take(loaded)
        guard let result else { throw StoreError.newerVersion }
        return result
    }

    private func take(_ loaded: LibraryListFile<LibraryFolder>.Loaded) {
        tree = LibraryFolderTree(folders: loaded.items)
        stamp = loaded.stamp
        newerThanKnown = loaded.isNewer
    }
}

extension LibraryFolder: LibraryListItem {
    static var listName: String { "folders" }
}
