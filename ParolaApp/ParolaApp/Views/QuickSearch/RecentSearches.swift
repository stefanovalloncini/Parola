import Foundation

/// The last searches a person opened a result from, newest first.
struct RecentSearches: Equatable {
    static let capacity = 8

    private(set) var queries: [String] = []

    mutating func note(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        queries.removeAll { Self.sameSearch($0, trimmed) }
        queries.insert(trimmed, at: 0)
        if queries.count > Self.capacity { queries.removeLast(queries.count - Self.capacity) }
    }

    mutating func clear() {
        queries.removeAll()
    }

    private static func sameSearch(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    var encoded: String {
        let data = (try? JSONEncoder().encode(queries)) ?? Data()
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    init() {}

    init(decoding raw: String) {
        guard let data = raw.data(using: .utf8), let decoded = try? JSONDecoder().decode([String].self, from: data) else { return }
        for query in decoded.reversed() { note(query) }
    }
}

/// `RecentSearches` kept in one defaults key, on this Mac only.
@MainActor
final class RecentSearchStore {
    nonisolated static let key = "search.recentQueries"

    private let defaults: UserDefaults
    private(set) var searches: RecentSearches

    init(defaults: UserDefaults) {
        self.defaults = defaults
        searches = RecentSearches(decoding: defaults.string(forKey: Self.key) ?? "[]")
    }

    var queries: [String] { searches.queries }

    func note(_ query: String) {
        searches.note(query)
        defaults.set(searches.encoded, forKey: Self.key)
    }

    func clear() {
        searches.clear()
        defaults.removeObject(forKey: Self.key)
    }
}
