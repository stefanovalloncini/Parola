import Foundation

protocol LibraryListItem: Codable, Sendable {
    /// The array's key in the file, and the file's own name.
    static var listName: String { get }
}

/// A short list the library keeps beside its entries, in `<library>/.folders/<name>.json`. Every edit takes the lock,
/// re-reads the file, applies the change and replaces the file atomically, so two processes never overwrite each other.
struct LibraryListFile<Item: LibraryListItem>: Sendable {
    struct Stamp: Equatable, Sendable {
        var modified: timespec?
        var size: Int64?
        var inode: UInt64?

        static func == (lhs: Stamp, rhs: Stamp) -> Bool {
            lhs.modified?.tv_sec == rhs.modified?.tv_sec
                && lhs.modified?.tv_nsec == rhs.modified?.tv_nsec
                && lhs.size == rhs.size
                && lhs.inode == rhs.inode
        }
    }

    struct Loaded: Sendable {
        var items: [Item]
        /// Written by a newer version of Parola, so it is read and never replaced.
        var isNewer: Bool
        var stamp: Stamp
    }

    private enum Outcome {
        case missing
        case ok([Item])
        case newer([Item])
        case unreadable
    }

    private struct Contents: Codable {
        struct Key: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        var version: Int
        var items: [Item]

        init(version: Int, items: [Item]) {
            self.version = version
            self.items = items
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Key.self)
            version = try container.decode(Int.self, forKey: Key(stringValue: "version"))
            items = try container.decode([Item].self, forKey: Key(stringValue: Item.listName))
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: Key.self)
            try container.encode(version, forKey: Key(stringValue: "version"))
            try container.encode(items, forKey: Key(stringValue: Item.listName))
        }
    }

    private struct VersionOnly: Decodable { var version: Int }

    let version: Int
    let directoryURL: URL
    let fileURL: URL
    let lockURL: URL

    init(libraryURL: URL, version: Int) {
        self.version = version
        directoryURL = libraryURL.appendingPathComponent(".folders", isDirectory: true)
        fileURL = directoryURL.appendingPathComponent("\(Item.listName).json")
        lockURL = directoryURL.appendingPathComponent("\(Item.listName).lock")
    }

    func createDirectory() {
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    }

    /// The list as the file has it. An unreadable file reads as empty; the owner also moves it aside.
    func load(movingUnreadableAside: Bool) -> Loaded {
        let (outcome, stamp) = read()
        switch outcome {
        case .missing: return Loaded(items: [], isNewer: false, stamp: stamp)
        case .ok(let items): return Loaded(items: items, isNewer: false, stamp: stamp)
        case .newer(let items): return Loaded(items: items, isNewer: true, stamp: stamp)
        case .unreadable:
            if movingUnreadableAside { setAsideUnreadable() }
            return Loaded(items: [], isNewer: false, stamp: self.stamp())
        }
    }

    /// `change` returns the list to write (nil for no change) and the result; a newer file is left alone and the result is nil.
    func edit<T>(_ change: ([Item]) throws -> ([Item]?, T)) throws -> (loaded: Loaded, result: T?) {
        createDirectory()
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        flock(descriptor, LOCK_EX)
        defer {
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
        var (outcome, stamp) = read()
        if case .unreadable = outcome {
            moveAsideUnreadable()
            (outcome, stamp) = read()
        }
        let existing: [Item]
        switch outcome {
        case .newer(let items): return (Loaded(items: items, isNewer: true, stamp: stamp), nil)
        case .ok(let items): existing = items
        case .missing, .unreadable: existing = []
        }
        let (updated, result) = try change(existing)
        guard let updated else { return (Loaded(items: existing, isNewer: false, stamp: stamp), result) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(Contents(version: version, items: updated)).write(to: fileURL, options: .atomic)
        return (Loaded(items: updated, isNewer: false, stamp: self.stamp()), result)
    }

    func stamp() -> Stamp {
        var info = stat()
        guard stat(fileURL.path, &info) == 0 else { return Stamp() }
        return Stamp(modified: info.st_mtimespec, size: Int64(info.st_size), inode: UInt64(info.st_ino))
    }

    private func read() -> (Outcome, Stamp) {
        let before = stamp()
        guard let data = try? Data(contentsOf: fileURL) else {
            return (FileManager.default.fileExists(atPath: fileURL.path) ? .unreadable : .missing, before)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let contents = try? decoder.decode(Contents.self, from: data) {
            return (contents.version > version ? .newer(contents.items) : .ok(contents.items), before)
        }
        if let header = try? decoder.decode(VersionOnly.self, from: data), header.version > version {
            return (.newer([]), before)
        }
        return (.unreadable, before)
    }

    /// Under the lock, so a file another process has just replaced isn't moved aside by mistake.
    private func setAsideUnreadable() {
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
        guard descriptor >= 0 else { return }
        flock(descriptor, LOCK_EX)
        defer {
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
        if case .unreadable = read().0 { moveAsideUnreadable() }
    }

    private func moveAsideUnreadable() {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withDashSeparatorInDate]
        let day = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "")
        var destination = directoryURL.appendingPathComponent("\(Item.listName)-unreadable-\(day).json")
        var attempt = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = directoryURL.appendingPathComponent("\(Item.listName)-unreadable-\(day)-\(attempt).json")
            attempt += 1
        }
        do {
            try FileManager.default.moveItem(at: fileURL, to: destination)
            ParolaLog.error(.library, "a library list could not be read and was moved aside")
        } catch {
            ParolaLog.error(.library, "a library list could not be read and could not be moved aside", [.error: .error(error)])
        }
    }
}
