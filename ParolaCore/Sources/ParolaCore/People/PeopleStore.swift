import Foundation

public actor PeopleStore {
    public static var defaultStorageURL: URL {
        AppVariant.current.applicationSupport.appending(path: "People.json")
    }

    /// How many colours a person can take. Matches the app's speaker palette.
    public static let colorCount = 7

    private let storageURL: URL
    public private(set) var people: [Person]

    public init(storageURL: URL = PeopleStore.defaultStorageURL) {
        self.storageURL = storageURL
        self.people = Self.readPeople(at: storageURL)
        if Self.spreadDefaultColours(&people) {
            Self.write(people, to: storageURL)
        }
    }

    /// The people stored at `url`, read without touching the file, for a process that only looks people up.
    public static func readPeople(at url: URL) -> [Person] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        guard let people = decoded(data) else {
            ParolaLog.error(.library, "the people file does not decode and is left as it is")
            return []
        }
        return people
    }

    private static func decoded(_ data: Data) -> [Person]? {
        try? JSONDecoder().decode([Person].self, from: data)
    }

    /// A directory written before people carried a colour decodes with everybody on the first one.
    /// Spread those over the palette once; a colour already chosen stays where it is, and a single
    /// person on the default is the ordinary case, not a legacy one.
    static func spreadDefaultColours(_ people: inout [Person]) -> Bool {
        let onDefault = people.indices.filter { people[$0].colorIndex == 0 }
        guard onDefault.count > 1 else { return false }
        var taken = Set(people.map(\.colorIndex))
        for index in onDefault.dropFirst() {
            let free = (0..<colorCount).first { !taken.contains($0) } ?? (index % colorCount)
            taken.insert(free)
            people[index].colorIndex = free
        }
        return true
    }

    /// A name that matches someone already in the directory, in any casing, counts a use for them and keeps their stored spelling.
    /// An `email` they don't have yet is added to them.
    @discardableResult
    public func recordUsage(name: String, email: String? = nil, at date: Date = Date()) -> Person {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Person(name: trimmed, lastUsedAt: date) }
        let normalizedKey = Self.normalize(trimmed)
        let address = email.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.flatMap { $0.isEmpty ? nil : $0 }
        if let idx = people.firstIndex(where: { Self.normalize($0.name) == normalizedKey }) {
            people[idx].lastUsedAt = date
            people[idx].usageCount += 1
            if let address, !people[idx].has(email: address) { people[idx].emails.append(address) }
            save()
            return people[idx]
        } else {
            let person = Person(name: trimmed, lastUsedAt: date, colorIndex: nextColorIndex(), emails: address.map { [$0] } ?? [])
            people.append(person)
            save()
            return person
        }
    }

    public func suggestions(limit: Int = 10) -> [Person] {
        Array(people.sorted { $0.lastUsedAt > $1.lastUsedAt }.prefix(limit))
    }

    /// The people worth offering first: the most assigned, then the most recently used.
    public func mostUsed(limit: Int = 5) -> [Person] {
        let sorted = people.sorted {
            $0.usageCount == $1.usageCount ? $0.lastUsedAt > $1.lastUsedAt : $0.usageCount > $1.usageCount
        }
        return Array(sorted.prefix(limit))
    }

    /// The person marked as you, if anyone is.
    public var me: Person? {
        people.first(where: \.isMe)
    }

    /// Marks one person as you and clears the mark from everyone else; nil clears it. An id the
    /// directory doesn't hold changes nothing.
    public func markAsMe(_ id: UUID?) {
        if let id, !people.contains(where: { $0.id == id }) { return }
        var changed = false
        for index in people.indices where people[index].isMe != (people[index].id == id) {
            people[index].isMe.toggle()
            changed = true
        }
        if changed { save() }
    }

    public func person(named name: String) -> Person? {
        let key = Self.normalize(name.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !key.isEmpty else { return nil }
        return people.first { Self.normalize($0.name) == key }
    }

    /// Folds `source` into `target`: usage counts add up, the newer date wins, the "me" mark moves
    /// over, and `source` is gone.
    @discardableResult
    public func merge(_ source: UUID, into target: UUID) -> Person? {
        guard source != target,
              let sourceIndex = people.firstIndex(where: { $0.id == source }),
              let targetIndex = people.firstIndex(where: { $0.id == target }) else { return nil }
        let absorbed = people[sourceIndex]
        people[targetIndex].usageCount += absorbed.usageCount
        if absorbed.lastUsedAt > people[targetIndex].lastUsedAt {
            people[targetIndex].lastUsedAt = absorbed.lastUsedAt
        }
        if absorbed.isMe { people[targetIndex].isMe = true }
        people[targetIndex].emails += absorbed.emails.filter { !people[targetIndex].has(email: $0) }
        people.remove(at: sourceIndex)
        save()
        movePhoto(from: source, to: target)
        return people.first { $0.id == target }
    }

    /// Forgets a person. The names they were assigned to stay where they are.
    @discardableResult
    public func delete(_ id: UUID) -> Bool {
        let before = people.count
        people.removeAll { $0.id == id }
        let removed = people.count != before
        if removed {
            save()
            removePhoto(for: id)
        }
        return removed
    }

    /// Puts a deleted person back as they were, at `position` in the directory and with the photo they had, for the
    /// undo of a delete. Refuses while someone holds their id or their name; their "me" mark comes back only while
    /// nobody else holds it.
    @discardableResult
    public func restore(_ person: Person, at position: Int, photo: Data? = nil) -> Bool {
        guard !people.contains(where: { $0.id == person.id }), self.person(named: person.name) == nil else { return false }
        var restored = person
        if restored.isMe, people.contains(where: \.isMe) { restored.isMe = false }
        people.insert(restored, at: min(max(position, 0), people.count))
        save()
        if let photo { writePhoto(photo, for: person.id) }
        return true
    }

    /// Renames a person while preserving `lastUsedAt` and `usageCount`.
    @discardableResult
    public func rename(_ id: UUID, to newName: String) -> Person? {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = people.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        let normalized = Self.normalize(trimmed)
        if let existing = people.firstIndex(where: { $0.id != id && Self.normalize($0.name) == normalized }) {
            let absorbed = people[idx]
            people[existing].usageCount += absorbed.usageCount
            if absorbed.lastUsedAt > people[existing].lastUsedAt {
                people[existing].lastUsedAt = absorbed.lastUsedAt
            }
            if absorbed.isMe { people[existing].isMe = true }
            people[existing].emails += absorbed.emails.filter { !people[existing].has(email: $0) }
            people[existing].name = trimmed
            people.remove(at: idx)
            save()
            movePhoto(from: id, to: people[existing > idx ? existing - 1 : existing].id)
            return people[existing > idx ? existing - 1 : existing]
        }
        people[idx].name = trimmed
        save()
        return people[idx]
    }

    // MARK: - Photos

    /// The folder beside the people file that holds their photos, one PNG per person, named by id.
    public var photosDirectory: URL {
        storageURL.deletingLastPathComponent().appending(path: "People Photos", directoryHint: .isDirectory)
    }

    /// A person's photo as stored, or nil when they have none.
    public func photo(for id: UUID) -> Data? {
        try? Data(contentsOf: photoURL(id))
    }

    /// The photos of everyone in the directory who has one.
    public func photos() -> [UUID: Data] {
        var found: [UUID: Data] = [:]
        for person in people {
            if let data = photo(for: person.id) { found[person.id] = data }
        }
        return found
    }

    /// Gives a person the picture in `imageData` as their photo, cut and scaled by ``PersonPhoto/square(from:side:)``.
    /// Returns what was stored; nil for a person the directory doesn't hold or data that isn't a picture.
    @discardableResult
    public func setPhoto(_ imageData: Data, for id: UUID) -> Data? {
        guard people.contains(where: { $0.id == id }), let square = PersonPhoto.square(from: imageData),
              writePhoto(square, for: id) else { return nil }
        return square
    }

    /// Removes a person's photo, if they have one.
    public func removePhoto(for id: UUID) {
        try? FileManager.default.removeItem(at: photoURL(id))
    }

    private func photoURL(_ id: UUID) -> URL {
        photosDirectory.appending(path: "\(id.uuidString).png")
    }

    @discardableResult
    private func writePhoto(_ data: Data, for id: UUID) -> Bool {
        try? FileManager.default.createDirectory(at: photosDirectory, withIntermediateDirectories: true)
        return (try? data.write(to: photoURL(id), options: .atomic)) != nil
    }

    /// The kept person's own photo wins; the folded one's moves over only when they have none.
    private func movePhoto(from source: UUID, to target: UUID) {
        let files = FileManager.default
        if !files.fileExists(atPath: photoURL(target).path), files.fileExists(atPath: photoURL(source).path) {
            try? files.moveItem(at: photoURL(source), to: photoURL(target))
        } else {
            removePhoto(for: source)
        }
    }

    /// The lowest colour nobody holds, so a deleted person's colour comes back into use.
    private func nextColorIndex() -> Int {
        let taken = Set(people.map(\.colorIndex))
        return (0..<Self.colorCount).first { !taken.contains($0) } ?? (people.count % Self.colorCount)
    }

    static func normalize(_ name: String) -> String {
        Person.normalizedName(name)
    }

    private func save() {
        Self.write(people, to: storageURL)
    }

    private static func write(_ people: [Person], to url: URL) {
        let parent = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(people), setAsideUnreadable(at: url) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Moves a file that doesn't read as people to `<name>.unreadable` unless an earlier one is there; false if it can't.
    private static func setAsideUnreadable(at url: URL) -> Bool {
        let files = FileManager.default
        guard files.fileExists(atPath: url.path), (try? Data(contentsOf: url)).flatMap(decoded) == nil else { return true }
        let aside = url.deletingLastPathComponent().appending(path: url.lastPathComponent + ".unreadable")
        guard !files.fileExists(atPath: aside.path) else {
            ParolaLog.error(.library, "the people file did not decode and was replaced; an earlier copy stays set aside")
            return true
        }
        do {
            try files.moveItem(at: url, to: aside)
            ParolaLog.error(.library, "the people file did not decode and was set aside before it was replaced")
            return true
        } catch {
            ParolaLog.error(.library, "the people file did not decode and could not be set aside", [.error: .error(error)])
            return false
        }
    }
}
