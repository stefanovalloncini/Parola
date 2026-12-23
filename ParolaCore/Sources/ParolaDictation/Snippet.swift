import Foundation
import ParolaCore

public struct Snippet: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public var trigger: String
    public var replacement: String
    public var enabled: Bool

    public init(
        id: UUID = UUID(),
        trigger: String,
        replacement: String,
        enabled: Bool = true
    ) {
        self.id = id
        self.trigger = trigger
        self.replacement = replacement
        self.enabled = enabled
    }

    public enum CodingKeys: String, CodingKey {
        case id, trigger, replacement, enabled
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        trigger = try container.decode(String.self, forKey: .trigger)
        replacement = try container.decode(String.self, forKey: .replacement)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

/// What a snippet's text can hold in double braces, filled in each time the snippet is inserted.
public enum SnippetVariable: String, CaseIterable, Sendable {
    case date = "DATE"
    case time = "TIME"
    case isoDate = "ISODATE"
    case clipboard = "CLIPBOARD"
    case selection = "SELECTION"
    case app = "APP"
    case name = "NAME"
    case firstName = "FIRSTNAME"

    /// How the variable is written in a snippet's text, as in `{{DATE}}`.
    public var token: String { "{{\(rawValue)}}" }

    /// Whether the iPhone fills it in too: dictation there has no clipboard, selection, app or name to read, so those come out empty.
    public var isFilledOnIPhone: Bool {
        switch self {
        case .date, .time, .isoDate: true
        case .clipboard, .selection, .app, .name, .firstName: false
        }
    }
}

extension Snippet {
    public static let defaultsKey = "snippets"

    /// The snippets the app keeps in `defaults`. Reads only, as ``TranscriptRules/wordList(from:)`` does.
    public static func stored(in defaults: UserDefaults) -> [Snippet] {
        defaults.readJSON([Snippet].self, forKey: defaultsKey) ?? []
    }
}

extension [Snippet] {
    /// The snippets a typed id or trigger names.
    public func entries(named name: String) -> [Snippet] {
        if let id = UUID(uuidString: name) { return filter { $0.id == id } }
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return key.isEmpty ? [] : filter { $0.trigger.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key }
    }

    /// The snippets of an imported file this list has no trigger for. One whose id is taken, by a snippet whose trigger was edited since, gets an id of its own.
    public func missing(from imported: [Snippet]) -> [Snippet] {
        let triggers = Set(map { $0.trigger.lowercased() })
        var ids = Set(map(\.id))
        return imported.filter { !triggers.contains($0.trigger.lowercased()) }.map { snippet in
            guard !ids.insert(snippet.id).inserted else { return snippet }
            return Snippet(trigger: snippet.trigger, replacement: snippet.replacement, enabled: snippet.enabled)
        }
    }
}
