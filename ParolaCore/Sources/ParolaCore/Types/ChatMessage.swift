import Foundation

public struct ChatMessage: Codable, Sendable, Hashable, Identifiable {
    public enum Role: String, Codable, Sendable {
        case user
        case assistant
    }

    public let id: UUID
    public let role: Role
    public let text: String
    public let createdAt: Date
    /// True for a reply that stopped at the model's length limit; nil for any other message.
    public let cutOff: Bool?

    public init(id: UUID = UUID(), role: Role, text: String, createdAt: Date = Date(), cutOff: Bool? = nil) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.cutOff = cutOff
    }
}
