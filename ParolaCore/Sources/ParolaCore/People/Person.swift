import Foundation

public struct Person: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public var name: String
    public var lastUsedAt: Date
    public var usageCount: Int
    /// Index into the speaker palette the app draws chips with, fixed when the person is created.
    public var colorIndex: Int
    /// Whether this person is you. At most one person in a directory is.
    public var isMe: Bool
    /// Addresses a calendar guest list gave this person, kept only to know them again in the next guest list.
    public var emails: [String]

    public init(
        id: UUID = UUID(), name: String, lastUsedAt: Date = Date(), usageCount: Int = 1, colorIndex: Int = 0, isMe: Bool = false,
        emails: [String] = []
    ) {
        self.id = id
        self.name = name
        self.lastUsedAt = lastUsedAt
        self.usageCount = usageCount
        self.colorIndex = colorIndex
        self.isMe = isMe
        self.emails = emails
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, lastUsedAt, usageCount, colorIndex, isMe, emails
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        lastUsedAt = try c.decode(Date.self, forKey: .lastUsedAt)
        usageCount = try c.decode(Int.self, forKey: .usageCount)
        colorIndex = try c.decodeIfPresent(Int.self, forKey: .colorIndex) ?? 0
        isMe = try c.decodeIfPresent(Bool.self, forKey: .isMe) ?? false
        emails = try c.decodeIfPresent([String].self, forKey: .emails) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(lastUsedAt, forKey: .lastUsedAt)
        try c.encode(usageCount, forKey: .usageCount)
        try c.encode(colorIndex, forKey: .colorIndex)
        try c.encode(isMe, forKey: .isMe)
        if !emails.isEmpty { try c.encode(emails, forKey: .emails) }
    }
}

public extension Person {
    /// The form two names are compared in: trimmed, composition-folded, lowercased. The store and
    /// the app both match on this, so "josé" and "Jose\u{0301}" are one person everywhere.
    static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
            .localizedLowercase
    }
}
