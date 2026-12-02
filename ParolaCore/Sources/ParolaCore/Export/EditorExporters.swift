import Foundation

/// Renders the transcript as DOTE JSON: a `lines` array, each line with its start and end as `HH:MM:SS.mmm`,
/// the speaker's designation and the text.
public struct DoteExporter: TranscriptExporter {
    public let format: ExportFormat = .dote
    public let spec: ExportSpec

    /// What a line without a speaker label is designated, since every line names one.
    static let unnamedSpeaker = "Speaker 1"

    public init(spec: ExportSpec = .standard(for: .dote)) {
        self.spec = spec
    }

    private struct Document: Encodable {
        let lines: [Line]
    }

    private struct Line: Encodable {
        let startTime: String
        let endTime: String
        let speakerDesignation: String
        let text: String
    }

    public func encode(_ transcript: Transcript) throws -> Data {
        let lines = transcript.segments.compactMap { segment -> Line? in
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return Line(
                startTime: Format.subtitleTimestamp(segment.start, msSeparator: "."),
                endTime: Format.subtitleTimestamp(max(segment.end, segment.start), msSeparator: "."),
                speakerDesignation: Format.presentationSpeakerLabel(segment.speaker) ?? Self.unnamedSpeaker,
                text: text
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Document(lines: lines)) + utf8("\n")
    }
}
