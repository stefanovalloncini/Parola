import CryptoKit
import Foundation

/// A name the conversation gives a speaker nobody named, with the line that gave it away. It is only ever offered:
/// nothing names the speaker until the person asks for it.
public struct SpeakerNameSuggestion: Codable, Sendable, Hashable {
    public enum Evidence: String, Codable, Sendable {
        /// The speaker says their own name: "I'm Anna".
        case introduction
        /// Another speaker calls the name and this speaker talks next: "Anna, what do you think?"
        case address
    }

    /// The speaker label the name is for, as the segments carry it.
    public var label: String
    /// The name offered: a calendar guest's full name when the one heard points at a single guest, else the name heard.
    public var name: String
    /// The name as the line says it.
    public var heard: String
    /// The words of the line that gave the name away, as the transcript has them.
    public var quote: String
    public var segmentID: Int
    public var evidence: Evidence

    public init(label: String, name: String, heard: String, quote: String, segmentID: Int, evidence: Evidence) {
        self.label = label
        self.name = name
        self.heard = heard
        self.quote = quote
        self.segmentID = segmentID
        self.evidence = evidence
    }
}

/// A name the person turned down for one speaker of one entry.
public struct DismissedSpeakerName: Codable, Sendable, Hashable {
    public var label: String
    public var name: String

    public init(label: String, name: String) {
        self.label = label
        self.name = name
    }

    func matches(label other: String, name candidate: String) -> Bool {
        label == other && SpeakerNameText.words(of: name) == SpeakerNameText.words(of: candidate)
    }
}

/// What an entry keeps of its name suggestions: the ones offered, the ones turned down, and the transcript last read.
public struct SpeakerNameSuggestions: Codable, Sendable, Equatable {
    public var offered: [SpeakerNameSuggestion]
    public var dismissed: [DismissedSpeakerName]
    /// ``key(of:)`` of the transcript the last run read, so a run on its own never reads the same transcript twice.
    public var readTranscript: String?

    public init(offered: [SpeakerNameSuggestion] = [], dismissed: [DismissedSpeakerName] = [], readTranscript: String? = nil) {
        self.offered = offered
        self.dismissed = dismissed
        self.readTranscript = readTranscript
    }

    public var isEmpty: Bool { offered.isEmpty && dismissed.isEmpty && readTranscript == nil }

    public func isDismissed(label: String, name: String) -> Bool {
        dismissed.contains { $0.matches(label: label, name: name) }
    }

    /// Stands for the transcript's words and who says them, nothing else.
    public static func key(of transcript: Transcript) -> String {
        var hasher = SHA256()
        for segment in transcript.segments {
            hasher.update(data: Data((segment.speaker ?? "").utf8))
            hasher.update(data: Data([0x1F]))
            hasher.update(data: Data(segment.text.utf8))
            hasher.update(data: Data([0x1E]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private enum CodingKeys: String, CodingKey {
        case offered, dismissed, readTranscript
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        offered = (try? c.decodeIfPresent([SpeakerNameSuggestion].self, forKey: .offered)) ?? []
        dismissed = (try? c.decodeIfPresent([DismissedSpeakerName].self, forKey: .dismissed)) ?? []
        readTranscript = try? c.decodeIfPresent(String.self, forKey: .readTranscript)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if !offered.isEmpty { try c.encode(offered, forKey: .offered) }
        if !dismissed.isEmpty { try c.encode(dismissed, forKey: .dismissed) }
        try c.encodeIfPresent(readTranscript, forKey: .readTranscript)
    }
}
