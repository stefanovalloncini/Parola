import Foundation

/// A guest of the calendar event a meeting was recorded during, kept with the recording so its speakers can be named
/// from the guest list. The email is kept only to match the guest to a person; it is never shown.
public struct SpeakerCandidate: Codable, Sendable, Hashable {
    public var name: String
    public var email: String?

    public init(name: String, email: String? = nil) {
        self.name = name
        self.email = email
    }
}

public extension Person {
    /// Whether this person was given `email`, compared without case.
    func has(email: String) -> Bool {
        let key = email.lowercased()
        return emails.contains { $0.lowercased() == key }
    }
}
