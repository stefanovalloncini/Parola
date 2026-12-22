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
