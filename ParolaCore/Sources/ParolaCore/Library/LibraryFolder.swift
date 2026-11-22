import Foundation

public struct LibraryFolder: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var name: String
    public var parentID: UUID?
    public var createdAt: Date
    /// A colour name the app maps to its palette; nil, or a name it doesn't know, draws the plain folder.
    public var color: String?
    /// An SF Symbol name; nil draws the plain folder.
    public var symbol: String?
    /// When the folder was pinned to the front of the Library's shelf, nil while it isn't.
    public var pinnedAt: Date?

    public init(
        id: UUID = UUID(), name: String, parentID: UUID? = nil, createdAt: Date = Date(),
        color: String? = nil, symbol: String? = nil, pinnedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.parentID = parentID
        self.createdAt = createdAt
        self.color = color
        self.symbol = symbol
        self.pinnedAt = pinnedAt
    }

    public var isPinned: Bool { pinnedAt != nil }

    /// Two folder names are the same name when they match here: trimmed, composition-folded, lowercased.
    public static func normalizedName(_ name: String) -> String {
        Person.normalizedName(name)
    }

    /// A name as it is stored: trimmed, with "/" turned into "-" because the CLI and MCP address folders by path.
    public static func cleanedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
    }
}

/// What a folder holds, its subfolders included, read in one pass over the library.
public struct LibraryFolderSummary: Sendable, Equatable {
    public var count = 0
    public var seconds: Double = 0
    /// The newest edit or arrival among its transcripts.
    public var lastChange: Date?
    /// The newest open, edit or arrival among its transcripts.
    public var lastUsed: Date?

    public init(count: Int = 0, seconds: Double = 0, lastChange: Date? = nil, lastUsed: Date? = nil) {
        self.count = count
        self.seconds = seconds
        self.lastChange = lastChange
        self.lastUsed = lastUsed
    }

    mutating func add(_ other: LibraryFolderSummary) {
        count += other.count
        seconds += other.seconds
        lastChange = Self.later(lastChange, other.lastChange)
        lastUsed = Self.later(lastUsed, other.lastUsed)
    }

    mutating func add(_ entry: LibraryEntry) {
        let changed = entry.updatedAt.map { max($0, entry.createdAt) } ?? entry.createdAt
        count += 1
        seconds += entry.durationSeconds ?? 0
        lastChange = Self.later(lastChange, changed)
        lastUsed = Self.later(lastUsed, Self.later(changed, entry.lastOpenedAt))
    }

    private static func later(_ lhs: Date?, _ rhs: Date?) -> Date? {
        guard let lhs else { return rhs }
        guard let rhs else { return lhs }
        return max(lhs, rhs)
    }
}

/// A folder path that names nothing or several folders; the message lists the paths that exist.
public struct LibraryFolderPathError: Error, LocalizedError, Equatable, Sendable {
    public let message: String
    public var errorDescription: String? { message }
}

public enum LibraryFolderMatch: Sendable, Equatable {
    case found(LibraryFolder)
    case notFound
    case ambiguous([LibraryFolder])
}

/// The folder list as one value: sorted children, subtrees, paths and per-folder counts. Every walk is
/// iterative with a visited set, so a file edited by hand into a loop can't spin it.
public struct LibraryFolderTree: Sendable, Equatable {
    public static let empty = LibraryFolderTree(folders: [])

    public let folders: [LibraryFolder]
    private let byID: [UUID: LibraryFolder]
    private let sortedChildren: [UUID?: [LibraryFolder]]

    /// Cleans what it is given without writing anything back: a repeated ID keeps its first record, a
    /// folder whose parent is missing moves to the top level, and a loop is broken where the walk comes back round.
    public init(folders raw: [LibraryFolder]) {
        var seen = Set<UUID>()
        var unique: [LibraryFolder] = []
        for folder in raw where seen.insert(folder.id).inserted {
            unique.append(folder)
        }
        var parents: [UUID: UUID?] = [:]
        for folder in unique {
            let parent = folder.parentID.flatMap { seen.contains($0) ? $0 : nil }
            parents[folder.id] = .some(parent)
        }
        var settled = Set<UUID>()
        for folder in unique where !settled.contains(folder.id) {
            var walked = Set<UUID>()
            var current: UUID? = folder.id
            while let id = current, !settled.contains(id) {
                if !walked.insert(id).inserted {
                    parents[id] = .some(nil)
                    break
                }
                current = parents[id] ?? nil
            }
            settled.formUnion(walked)
        }
        let cleaned = unique.map { folder -> LibraryFolder in
            var copy = folder
            copy.parentID = parents[folder.id] ?? nil
            return copy
        }
        self.folders = cleaned
        self.byID = Dictionary(uniqueKeysWithValues: cleaned.map { ($0.id, $0) })
        self.sortedChildren = Dictionary(grouping: cleaned, by: { $0.parentID }).mapValues(Self.sortedByName)
    }

    private static func sortedByName(_ folders: [LibraryFolder]) -> [LibraryFolder] {
        folders.sorted { lhs, rhs in
            switch lhs.name.localizedStandardCompare(rhs.name) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame:
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        }
    }

    public var isEmpty: Bool { folders.isEmpty }

    public func children(of parentID: UUID?) -> [LibraryFolder] {
        sortedChildren[parentID] ?? []
    }

    public func folder(id: UUID) -> LibraryFolder? { byID[id] }

    public func contains(_ id: UUID) -> Bool { byID[id] != nil }

    /// The folder and everything below it, or empty for an ID the list doesn't hold.
    public func subtree(of id: UUID) -> Set<UUID> {
        guard byID[id] != nil else { return [] }
        var result: Set<UUID> = [id]
        var pending = [id]
        while let next = pending.popLast() {
            for child in sortedChildren[next] ?? [] where result.insert(child.id).inserted {
                pending.append(child.id)
            }
        }
        return result
    }

    /// Whether a sibling under `parentID` already has this name, compared the way folder names compare.
    public func isNameTaken(_ name: String, under parentID: UUID?, excluding id: UUID? = nil) -> Bool {
        let key = LibraryFolder.normalizedName(name)
        return children(of: parentID).contains { $0.id != id && LibraryFolder.normalizedName($0.name) == key }
    }

    /// The folders above this one, top level first, without the folder itself.
    public func ancestors(of id: UUID) -> [LibraryFolder] {
        var chain: [LibraryFolder] = []
        var visited: Set<UUID> = [id]
        var current = byID[id]?.parentID
        while let parentID = current, visited.insert(parentID).inserted, let parent = byID[parentID] {
            chain.append(parent)
            current = parent.parentID
        }
        return chain.reversed()
    }

    public func pathComponents(of id: UUID) -> [String]? {
        guard let folder = byID[id] else { return nil }
        return ancestors(of: id).map(\.name) + [folder.name]
    }

    /// "Clients/Acme", the form the CLI and MCP take.
    public func path(of id: UUID) -> String? {
        pathComponents(of: id)?.joined(separator: "/")
    }

    /// Every folder with its path, in the order a tree reads: each folder before its subfolders.
    public func paths() -> [(folder: LibraryFolder, path: String)] {
        var result: [(LibraryFolder, String)] = []
        var stack: [(LibraryFolder, String)] = children(of: nil).reversed().map { ($0, $0.name) }
        while let (folder, path) = stack.popLast() {
            result.append((folder, path))
            for child in children(of: folder.id).reversed() {
                stack.append((child, "\(path)/\(child.name)"))
            }
        }
        return result
    }

    /// Matches each component of "Clients/Acme" by normalized name, from the top level down.
    public func folder(atPath path: String) -> LibraryFolderMatch {
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
            .map { LibraryFolder.normalizedName(String($0)) }
            .filter { !$0.isEmpty }
        guard !components.isEmpty else { return .notFound }
        var parent: UUID?
        var found: LibraryFolder?
        for component in components {
            let matches = children(of: parent).filter { LibraryFolder.normalizedName($0.name) == component }
            guard let first = matches.first else { return .notFound }
            if matches.count > 1 { return .ambiguous(matches) }
            found = first
            parent = first.id
        }
        return found.map(LibraryFolderMatch.found) ?? .notFound
    }

    /// The folder a path names, or an error that lists the folders there are.
    public func resolve(path: String) throws -> LibraryFolder {
        let all = paths().map(\.path).joined(separator: ", ")
        switch folder(atPath: path) {
        case .found(let folder):
            return folder
        case .notFound:
            throw LibraryFolderPathError(message: isEmpty
                ? "There is no folder “\(path)”: this library has no folders yet."
                : "There is no folder “\(path)”. Folders: \(all).")
        case .ambiguous(let matches):
            let names = matches.compactMap { self.path(of: $0.id) }.joined(separator: ", ")
            throw LibraryFolderPathError(message: "“\(path)” matches more than one folder: \(names). Rename one of them in Parola first.")
        }
    }

    /// The one answer to "where is this entry filed": its folder when the list holds it, else nil.
    public func folderID(of entry: LibraryEntry) -> UUID? {
        resolved(entry.folderID)
    }

    public func resolved(_ folderID: UUID?) -> UUID? {
        folderID.flatMap { byID[$0] != nil ? $0 : nil }
    }

    /// Count, length and dates per folder, each folder's subfolders included: one walk per folder, not per entry.
    public func summaries(for entries: [LibraryEntry]) -> [UUID: LibraryFolderSummary] {
        var own: [UUID: LibraryFolderSummary] = [:]
        for entry in entries {
            guard let id = folderID(of: entry) else { continue }
            own[id, default: LibraryFolderSummary()].add(entry)
        }
        var result = own
        for (id, summary) in own {
            for ancestor in ancestors(of: id) {
                result[ancestor.id, default: LibraryFolderSummary()].add(summary)
            }
        }
        return result
    }

    /// The Library's folder shelf: pinned folders at any depth, the latest pin first, then the top-level
    /// ones by their last use, a folder's own creation counting as one.
    public func shelf(summaries: [UUID: LibraryFolderSummary]) -> [LibraryFolder] {
        let pinned = folders.filter(\.isPinned).sorted { lhs, rhs in
            if lhs.pinnedAt != rhs.pinnedAt { return (lhs.pinnedAt ?? .distantPast) > (rhs.pinnedAt ?? .distantPast) }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        func used(_ folder: LibraryFolder) -> Date {
            max(folder.createdAt, summaries[folder.id]?.lastUsed ?? .distantPast)
        }
        let rest = children(of: nil).filter { !$0.isPinned }.sorted { lhs, rhs in
            let left = used(lhs), right = used(rhs)
            if left != right { return left > right }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return pinned + rest
    }

    /// The top-level folder this one sits under, or the folder itself at the top level.
    public func root(of id: UUID) -> LibraryFolder? {
        ancestors(of: id).first ?? byID[id]
    }

    /// Entries per folder, counting each folder's subfolders too.
    public func counts(for entries: [LibraryEntry]) -> [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for entry in entries {
            guard let id = folderID(of: entry) else { continue }
            counts[id, default: 0] += 1
            for ancestor in ancestors(of: id) {
                counts[ancestor.id, default: 0] += 1
            }
        }
        return counts
    }
}
