import Foundation

/// A line the user wrote about a recording, with the moment it was begun in seconds from the recording's start.
public struct TakeNote: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var time: Double
    public var text: String

    public init(id: UUID = UUID(), time: Double, text: String) {
        self.id = id
        self.time = time
        self.text = text
    }
}

public extension Array where Element == TakeNote {
    /// Earliest first; notes at one time keep the order they were written in.
    func sortedByTime() -> [TakeNote] {
        enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)
    }

    /// What is worth keeping: earliest first, without the blank ones, each without the space around it.
    func tidied() -> [TakeNote] {
        sortedByTime().compactMap { note in
            var note = note
            note.text = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return note.text.isEmpty ? nil : note
        }
    }
}
