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

    /// Why this entry keeps another pair with its heard text out.
    public var refusal: String {
        let scope = appliesTo == .both ? "" : ", for \(appliesTo.rawValue) only"
        return "“\(heard)” is in Words already, written “\(written)”\(scope)\(enabled ? "" : ", switched off") (id \(id)). Remove that entry first, or change it in Settings ▸ Words and Snippets ▸ Words."
    }
}

/// What a pair another program sends does to the Words list.
public enum WordAddition: Equatable, Sendable {
    case new
    /// This entry is on and does all that was asked.
    case there(FindReplaceRule)
    /// This entry has the heard text but writes something else, is off or runs in fewer places.
    case refused(FindReplaceRule)
}

extension [FindReplaceRule] {
    /// Heard texts are the same ignoring case and the space around them.
    public func addition(heard: String, written: String, appliesTo: FindReplaceRule.AppliesTo) -> WordAddition {
        let key = Self.key(heard)
        let same = filter { Self.key($0.find) == key }
        guard let first = same.first else { return .new }
        let there = same.first { $0.replace == written && $0.enabled && ($0.appliesTo == .both || $0.appliesTo == appliesTo) }
        return there.map(WordAddition.there) ?? .refused(first)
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
