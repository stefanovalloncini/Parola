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

    /// The line notes for a newer transcript of the same audio: each goes to the segment that holds the moment its own began, else the next one.
    func notes(movedTo newer: [TranscriptSegment]) -> [Int: String] {
        let starts = Dictionary(segments.map { ($0.id, $0.start) }, uniquingKeysWith: { first, _ in first })
        let last = newer.droppingBlankText().last?.id
        var moved: [Int: String] = [:]
        for id in notes.keys.compactMap(Int.init).sorted() {
            guard let note = notes[String(id)] else { continue }
            let home = starts[id].flatMap { TakeMarkers.favoriteSegmentIDs(markers: [$0], segments: newer).first ?? last } ?? id
            moved[home] = moved[home].map { "\($0)\n\(note)" } ?? note
        }
        return moved
    }

    /// The favorites for a newer transcript of the same audio: the ones the take's markers pick there, and at their moments those a person starred.
    func favorites(movedTo newer: [TranscriptSegment], markers: [TimeInterval]) -> Set<Int> {
        let starred = favorites.subtracting(TakeMarkers.favoriteSegmentIDs(markers: markers, segments: segments))
        let moments = segments.filter { starred.contains($0.id) }.map(\.start)
        return Set(TakeMarkers.favoriteSegmentIDs(markers: markers + moments, segments: newer))
    }
}
