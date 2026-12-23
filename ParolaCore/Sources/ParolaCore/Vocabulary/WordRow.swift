import Foundation

/// An entry of the Words list as the command line, the MCP server and the automation bridge give it.
public struct WordRow: Codable, Sendable, Equatable {
    public let id: String
    public let heard: String
    public let written: String
    public let appliesTo: FindReplaceRule.AppliesTo
    public let enabled: Bool
    public let starred: Bool
    /// `heard` is a regular expression rather than text.
    public let regex: Bool
    /// How many times the entry changed text.
    public let used: Int

    public init(_ rule: FindReplaceRule) {
        id = rule.id.uuidString
        heard = rule.find
        written = rule.replace
        appliesTo = rule.appliesTo
        enabled = rule.enabled
        starred = rule.starred
        regex = rule.regex
        used = rule.hitCount
    }
}

extension [FindReplaceRule] {
    /// The entry that has this heard text already, ignoring case and the space around it.
    public func entry(heard: String) -> FindReplaceRule? {
        let key = Self.key(heard)
        return key.isEmpty ? nil : first { Self.key($0.find) == key }
    }

    /// The entries a typed id or heard text names; several can share one heard text.
    public func entries(named name: String) -> [FindReplaceRule] {
        if let id = UUID(uuidString: name) { return filter { $0.id == id } }
        let key = Self.key(name)
        return key.isEmpty ? [] : filter { Self.key($0.find) == key }
    }

    private static func key(_ heard: String) -> String {
        heard.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
