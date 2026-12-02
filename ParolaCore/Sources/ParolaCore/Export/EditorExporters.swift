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

/// Renders the transcript as an Avid caption file: a header, then each caption's start and end as
/// `HH:MM:SS:FF` timecodes at the export's frame rate and its lines, between the begin and end markers.
public struct AvidCaptionExporter: TranscriptExporter {
    public let format: ExportFormat = .avid
    public let spec: ExportSpec

    public init(spec: ExportSpec = .standard(for: .avid)) {
        self.spec = spec
    }

    private struct Caption {
        let start: Double
        let end: Double
        let lines: [String]
    }

    public func encode(_ transcript: Transcript) throws -> Data {
        guard options.captionLength.maxCharsPerLine != nil else { return written(asIs(transcript)) }
        return written(try packed(CaptionCues.sources(prepared: transcript, spec: spec, grouped: false)))
    }

    public func render(_ transcript: Transcript) throws -> Data {
        guard options.captionLength.maxCharsPerLine != nil else { return try encode(spec.prepared(transcript)) }
        return written(try packed(CaptionCues.sources(from: transcript, spec: spec)))
    }

    private func asIs(_ transcript: Transcript) -> [Caption] {
        transcript.segments.compactMap { segment in
            let body = CaptionWrapper.asIs(segment.text)
            guard !body.isEmpty else { return nil }
            let speaker = options.speakers ? Format.presentationSpeakerLabel(segment.speaker) : nil
            var lines = [speaker.map { "\($0): \(body)" } ?? body]
            if let translated = translation(for: segment, in: transcript) { lines.append(CaptionWrapper.asIs(translated)) }
            return Caption(start: segment.start, end: segment.end, lines: lines)
        }
    }

    private func packed(_ sources: [CaptionCueSource]) throws -> [Caption] {
        let prefix: (String) -> String = { "\($0): " }
        let limit = options.captionLength.maxCharsPerLine ?? .max
        return try CaptionCues.cues(for: sources, breaker: .characters(limit), speakerPrefix: prefix).map {
            Caption(start: $0.start, end: $0.end, lines: $0.shownLines(speakerPrefix: prefix))
        }
    }

    private func written(_ captions: [Caption]) -> Data {
        let rate = Self.nominalRate(options.frameRate)
        let starts = captions.map { Self.frames($0.start, rate: rate) }
        var out = "@ This file written with the Avid Caption plugin, version 1\n\n<begin subtitles>\n"
        for (index, caption) in captions.enumerated() {
            let start = starts[index]
            let next = index + 1 < starts.count ? starts[index + 1] : Int.max
            // Overlapping captions fail the import, so a caption ends where the next one starts.
            let end = max(start + 1, min(Self.frames(caption.end, rate: rate), next))
            out += "\(Self.timecode(start, rate: rate)) \(Self.timecode(end, rate: rate))\n"
            out += caption.lines.joined(separator: "\n") + "\n\n"
        }
        out += "<end subtitles>\n"
        return utf8(out)
    }

    /// Frames are counted at the whole rate a timecode label runs at: 29.97 labels its frames 0 to 29, like 30.
    static func nominalRate(_ rate: Double) -> Int {
        guard rate.isFinite, rate >= 1 else { return 30 }
        return Int(rate.rounded())
    }

    static func frames(_ seconds: Double, rate: Int) -> Int {
        Int(exactly: (max(0, seconds) * Double(rate)).rounded()) ?? Int(Int32.max)
    }

    static func timecode(_ frames: Int, rate: Int) -> String {
        let seconds = frames / rate
        return String(format: "%02d:%02d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60, frames % rate)
    }
}
