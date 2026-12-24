import Foundation

/// What the transcript the last Transcribe Again replaced was made with, and when.
public struct PreviousTranscriptStamp: Codable, Sendable, Equatable {
    public var modelName: String
    public var language: String
    public var transcribedAt: Date
    /// True when it was only its take's live text, so putting it back marks the entry again.
    public var isLiveText: Bool?

    public init(modelName: String, language: String, transcribedAt: Date, isLiveText: Bool? = nil) {
        self.modelName = modelName
        self.language = language
        self.transcribedAt = transcribedAt
        self.isLiveText = isLiveText
    }
}

extension LibraryEntry {
    /// When the transcript the entry holds was made.
    public var transcribedAt: Date { manifest.transcribedAt ?? manifest.createdAt }

    /// The transcript the last Transcribe Again replaced, while it is kept beside this one.
    public var previousTranscript: PreviousTranscriptStamp? { manifest.previousTranscript }
}

extension ParolaDocument {
    /// Takes the transcript the last Transcribe Again replaced, and its stamp, out of a copy of a library bundle.
    public static func dropPreviousTranscript(at bundleURL: URL) throws {
        PreviousTranscriptFile.remove(in: bundleURL)
        try updateManifestIfChanged(at: bundleURL) { $0.previousTranscript = nil }
    }
}

/// The replaced transcript's file in the entry's bundle. It keeps the words, their times and speakers and the edits made
/// to them; the summary, chapters, action items, translations and chat go, as Transcribe Again removes them.
enum PreviousTranscriptFile {
    static let name = "previous-transcript.json"

    static func url(in bundleURL: URL) -> URL {
        bundleURL.appendingPathComponent(name)
    }

    static func kept(_ transcript: Transcript) -> Transcript {
        var kept = transcript
        kept.summary = nil
        kept.chapters = nil
        kept.actionItems = nil
        kept.translation = nil
        kept.otherTranslations = nil
        kept.chatHistory = nil
        return kept
    }

    static func write(_ transcript: Transcript, in bundleURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(kept(transcript)).write(to: url(in: bundleURL), options: .atomic)
    }

    /// Nil when there is no file.
    static func read(in bundleURL: URL) throws -> Transcript? {
        let url = url(in: bundleURL)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var transcript = try decoder.decode(Transcript.self, from: Data(contentsOf: url))
        transcript.segments = transcript.segments.droppingBlankText()
        return transcript
    }

    static func remove(in bundleURL: URL) {
        try? FileManager.default.removeItem(at: url(in: bundleURL))
    }
}
