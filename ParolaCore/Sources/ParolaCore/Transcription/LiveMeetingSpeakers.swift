import Foundation

/// Names the speakers of a live meeting transcript, one confirmed segment at a time. Your side is decided at once from the
/// take's levels; the others get a Speaker N from the incremental labeler, a moment later.
public struct LiveMeetingSpeakers: Sendable {
    private static let padding: TimeInterval = 0.5

    private let feed: LiveTakeFeed
    private let meLabel: String
    private let labeler: (any StreamingSpeakerLabeler)?

    public init(feed: LiveTakeFeed, meLabel: String, labeler: (any StreamingSpeakerLabeler)?) {
        self.feed = feed
        self.meLabel = meLabel
        self.labeler = labeler
    }

    /// Whether a later label can still arrive for segments your side didn't speak.
    public var labelsOthers: Bool { labeler != nil }

    /// What a segment shows the moment it confirms: your label when your mic dominates its span, else the engine's own label.
    public func firstLabel(for segment: TranscriptSegment) -> String? {
        if feed.micDominates(from: segment.start, to: segment.end) { return meLabel }
        return segment.speaker
    }

    /// The Speaker N for a segment over the take's audio around it, or nil when there is no labeler or too little audio.
    public func laterLabel(for segment: TranscriptSegment) async -> String? {
        guard let labeler,
              let audio = feed.monoAudio(from: max(0, segment.start - Self.padding), to: segment.end + Self.padding)
        else { return nil }
        return await labeler.labelSpeaker(
            for: segment, audioWindow: audio.samples[...], windowStartTime: audio.start, sampleRate: Double(LiveTakeFeed.sampleRate)
        )
    }
}
