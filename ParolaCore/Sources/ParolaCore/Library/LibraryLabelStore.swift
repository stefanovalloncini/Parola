import Foundation

/// A label's colour, kept once for the library. Entries store label names; a label without a record here has no colour.
public struct LibraryLabel: Codable, Sendable, Hashable {
    public var name: String
    /// A colour name the app maps to its palette; nil, or a name it doesn't know, draws the neutral dot.
    public var color: String?

    public init(name: String, color: String? = nil) {
        self.name = name
        self.color = color
    }

    /// Two labels are the same label when they match here, as folder names do: trimmed, composition-folded, lowercased.
    public static func normalizedName(_ name: String) -> String {
        LibraryFolder.normalizedName(name)
    }

    /// The names trimmed, without blanks and without a second spelling of one already there.
    public static func distinct(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.compactMap { name in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(normalizedName(trimmed)).inserted else { return nil }
            return trimmed
        }
    }

    public static func contains(_ name: String, in labels: [String]) -> Bool {
        guard !labels.isEmpty else { return false }
        let key = normalizedName(name)
        return labels.contains { normalizedName($0) == key }
    }

    /// The labels without this one in any spelling, or with it at the end when it wasn't among them.
    public static func toggling(_ name: String, in labels: [String]) -> [String] {
        guard contains(name, in: labels) else { return distinct(labels + [name]) }
        let key = normalizedName(name)
        return labels.filter { normalizedName($0) != key }
    }

    /// Every label these lists carry, once each in its most used spelling, in reading order.
    public static func known(in lists: some Sequence<[String]>) -> [String] {
        var spellings: [String: [String: Int]] = [:]
        for name in lists.joined() { spellings[normalizedName(name), default: [:]][name, default: 0] += 1 }
        return spellings.values
            .compactMap { uses in uses.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key }
            .sorted { lhs, rhs in
                let order = lhs.localizedStandardCompare(rhs)
                return order == .orderedSame ? lhs < rhs : order == .orderedAscending
            }
    }

    /// The colour a label takes as it joins the library: the one it had before if no other has it now, else the first of `palette` still free.
    public static func newColor(had: String?, used: Set<String>, palette: [String]) -> String? {
        if let had, !used.contains(had) { return had }
        return palette.first { !used.contains($0) }
    }
}

/// Keeps the library's label colours in `<library>/.folders/labels.json`, beside the folder list. The app owns it and
/// edits it; the CLI and MCP server read it.
public actor LibraryLabelStore {
    public enum StoreError: Error, LocalizedError, Equatable {
        case newerVersion
        case readOnly

        public var errorDescription: String? {
            switch self {
            case .newerVersion: return "These labels were made by a newer version of Parola."
            case .readOnly: return "Only the Parola app changes labels."
            }
        }
    }

    public static let currentVersion = 1

    private let role: LibraryStore.Role
    private let file: LibraryListFile<LibraryLabel>
    private var stamp: LibraryListFile<LibraryLabel>.Stamp
    private var newerThanKnown: Bool

    public private(set) var labels: [LibraryLabel]
    /// What the file held when the store was built, for a caller that needs the colours before its first `await`.
    public nonisolated let initialLabels: [LibraryLabel]

    public var isReadOnly: Bool { role == .reader || newerThanKnown }

    public init(libraryURL: URL, role: LibraryStore.Role = .owner) {
        self.role = role
        file = LibraryListFile(libraryURL: libraryURL, version: Self.currentVersion)
        let loaded = file.load(movingUnreadableAside: role == .owner)
        labels = loaded.items
        stamp = loaded.stamp
        newerThanKnown = loaded.isNewer
        initialLabels = loaded.items
    }

    /// Picks up another process's write. True when the list changed.
    @discardableResult
    public func reloadIfChangedElsewhere() -> Bool {
        guard file.stamp() != stamp else { return false }
        let previous = labels
        take(file.load(movingUnreadableAside: role == .owner))
        return labels != previous
    }

    /// Writes each label's colour, or drops its record when the colour is nil; every other label stays as the file has it.
    public func set(_ changes: [LibraryLabel]) throws {
        guard role == .owner else { throw StoreError.readOnly }
        let (loaded, written) = try file.edit { list -> ([LibraryLabel]?, Bool) in
            var updated = list
            for change in changes {
                let key = LibraryLabel.normalizedName(change.name)
                updated.removeAll { LibraryLabel.normalizedName($0.name) == key }
                if change.color != nil { updated.append(change) }
            }
            updated.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return (updated == list ? nil : updated, true)
        }
        take(loaded)
        guard written != nil else { throw StoreError.newerVersion }
    }

    private func take(_ loaded: LibraryListFile<LibraryLabel>.Loaded) {
        labels = loaded.items
        stamp = loaded.stamp
        newerThanKnown = loaded.isNewer
    }
}

extension LibraryLabel: LibraryListItem {
    static var listName: String { "labels" }
}
