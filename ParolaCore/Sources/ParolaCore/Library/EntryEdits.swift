import Foundation

/// The parts of an entry a person edits after its transcript lands: the words, and the favorites, notes and speaker names that hang off them.
public struct EntryEdits: Equatable, Sendable {
    public var segments: [TranscriptSegment]
    public var favorites: Set<Int>
    public var notes: [String: String]
    public var speakerAssignments: [String: UUID]

    public init(
        segments: [TranscriptSegment] = [], favorites: Set<Int> = [], notes: [String: String] = [:],
        speakerAssignments: [String: UUID] = [:]
    ) {
        self.segments = segments
        self.favorites = favorites
        self.notes = notes
        self.speakerAssignments = speakerAssignments
    }

    public init(_ document: ParolaDocument) {
        self.init(
            segments: document.transcript.segments, favorites: Set(document.manifest.favoriteSegments),
            notes: document.manifest.segmentNotes, speakerAssignments: document.manifest.speakerAssignments
        )
    }
}
