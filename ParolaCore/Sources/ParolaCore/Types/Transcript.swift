import Foundation

public struct WordTiming: Codable, Hashable, Sendable, Identifiable {
    /// Position-based ID: segmentID followed by the word index within the segment.
    public var id: String
    public var word: String
    public var start: Double
    public var end: Double
    public var probability: Double
    public var speaker: String?
    /// True when the time was shared out after an edit rather than measured from the audio; nil means measured.
    public var estimated: Bool?

    public init(
        id: String,
        word: String,
        start: Double,
        end: Double,
        probability: Double,
        speaker: String? = nil,
        estimated: Bool? = nil
    ) {
        self.id = id
        self.word = word
        self.start = start
        self.end = end
        self.probability = probability
        self.speaker = speaker
        self.estimated = estimated
    }

    public var duration: Double { end - start }
}

public struct TranscriptSegment: Codable, Hashable, Sendable, Identifiable {
    public var id: Int
    public var start: Double
    public var end: Double
    public var text: String
    public var speaker: String?
    public var words: [WordTiming]?
    /// A paragraph break the user set: true starts a paragraph at this segment, false keeps the derived one from
    /// opening here, nil leaves it to the speaker and pause rules.
    public var paragraphBreak: Bool?

    public init(
        id: Int,
        start: Double,
        end: Double,
        text: String,
        speaker: String? = nil,
        words: [WordTiming]? = nil,
        paragraphBreak: Bool? = nil
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.text = text
        self.speaker = speaker
        self.words = words
        self.paragraphBreak = paragraphBreak
    }

    public var duration: Double { end - start }

    /// Returns the word being spoken at `time`, or nil if `time` is outside any word.
    public func word(at time: Double) -> WordTiming? {
        words?.first { time >= $0.start && time <= $0.end }
    }
}

public struct Transcript: Codable, Hashable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var segments: [TranscriptSegment]
    public var language: String
    public var modelName: String
    public var sourceURL: URL?
    public var durationSeconds: Double?
    /// Wall-clock seconds the engine run took, measured from the first engine call after any model
    /// download to the finished transcript. Nil for anything that did not run through a file
    /// transcription: imported subtitles, captions, dictation, live takes.
    public var transcriptionSeconds: Double?
    public var summary: Summary?
    /// Chapters generated on their own, kept whether or not there is a summary. Nil in bundles written before
    /// they had a place here, where the summary's chapters stand in.
    public var chapters: [Chapter]?
    public var chatHistory: [ChatMessage]?

    /// Set only when the caller left the language unset and the engine has something to say about
    /// it. `.assumed` means the language above is a guess the user should be given a chance to
    /// correct; nil means the run answered no such question.
    public var languageDetection: LanguageDetection?

    /// The transcript rendered in another language, the one shown beside it; nil when it has never been translated.
    public var translation: TranscriptTranslation?

    /// Translations into other languages, kept for when one is shown again: one per language, none in the shown one's
    /// language, and nil when there are none. ``showTranslation(_:)`` and ``removeShownTranslation()`` keep it so.
    public var otherTranslations: [TranscriptTranslation]?

    /// Action items found on their own, apart from the summary's; nil when none were ever looked for.
    public var actionItems: [ActionItem]?

    /// Why a run that asked for speakers came back without them; nil when it labelled them or never asked.
    public var speakersSkipped: SpeakersSkipped?

    /// The model that labelled the speakers, as ``ModelStore/speakerKitModelName`` names it; nil when none did or the
    /// transcript was saved before it was recorded.
    public var speakerModelName: String?

    /// Audio the run could not decode, damaged in the file or lost by the engine; nil when every part of it was decoded.
    public var skippedAudio: SkippedAudio?

    /// Set on a merged conversation when any of its tracks was read past as silence or had its language guessed, which the fields above keep only for one track at most,
    /// and on a transcript whose note of such a thing can't be read; nil otherwise.
    public var hasUnsureTrack: Bool?

    /// On a Whisper or online run that was told its language, or whose model knows only English: whether the recording itself was heard to be
    /// in that language, false too when it wasn't checked. Whisper told the wrong one writes something close to a translation. nil when the
    /// run was told none.
    public var isLanguageConfirmed: Bool?

    /// The audio track picked by hand that the run read, by its id in the file; nil when the run read what a player plays.
    public var audioTrack: Int32?

    /// The time the source video's timecode track starts at, in seconds as the timecode reads; nil when it has none
    /// or the transcript was saved before it was read.
    public var mediaTimecode: Double?

    /// What was written from words a trim later cut out of the recording, until it is written again; nil when nothing is.
    public var staleAfterTrim: [TrimStalePart]?

    public init(
        schemaVersion: Int = Transcript.currentSchemaVersion,
        segments: [TranscriptSegment],
        language: String,
        modelName: String,
        sourceURL: URL? = nil,
        durationSeconds: Double? = nil,
        transcriptionSeconds: Double? = nil,
        summary: Summary? = nil,
        chapters: [Chapter]? = nil,
        chatHistory: [ChatMessage]? = nil,
        languageDetection: LanguageDetection? = nil,
        translation: TranscriptTranslation? = nil,
        otherTranslations: [TranscriptTranslation]? = nil,
        actionItems: [ActionItem]? = nil,
        speakersSkipped: SpeakersSkipped? = nil,
        speakerModelName: String? = nil,
        skippedAudio: SkippedAudio? = nil,
        hasUnsureTrack: Bool? = nil,
        audioTrack: Int32? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.segments = segments
        self.language = language
        self.modelName = modelName
        self.sourceURL = sourceURL
        self.durationSeconds = durationSeconds
        self.transcriptionSeconds = transcriptionSeconds
        self.summary = summary
        self.chapters = chapters
        self.chatHistory = chatHistory
        self.languageDetection = languageDetection
        self.translation = translation
        self.otherTranslations = otherTranslations
        self.actionItems = actionItems
        self.speakersSkipped = speakersSkipped
        self.speakerModelName = speakerModelName
        self.skippedAudio = skippedAudio
        self.hasUnsureTrack = hasUnsureTrack
        self.audioTrack = audioTrack
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        segments = try c.decode([TranscriptSegment].self, forKey: .segments)
        language = try c.decode(String.self, forKey: .language)
        modelName = try c.decode(String.self, forKey: .modelName)
        sourceURL = try c.decodeIfPresent(URL.self, forKey: .sourceURL)
        durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds)
        transcriptionSeconds = try c.decodeIfPresent(Double.self, forKey: .transcriptionSeconds)
        summary = try c.decodeIfPresent(Summary.self, forKey: .summary)
        chapters = try c.decodeIfPresent([Chapter].self, forKey: .chapters)
        chatHistory = try c.decodeIfPresent([ChatMessage].self, forKey: .chatHistory)
        languageDetection = try c.decodeIfPresent(LanguageDetection.self, forKey: .languageDetection)
        translation = try c.decodeIfPresent(TranscriptTranslation.self, forKey: .translation)
        otherTranslations = try c.decodeIfPresent([TranscriptTranslation].self, forKey: .otherTranslations)
        actionItems = try c.decodeIfPresent([ActionItem].self, forKey: .actionItems)
        // A reason a later release adds reads as none, rather than failing the whole transcript.
        speakersSkipped = try? c.decodeIfPresent(SpeakersSkipped.self, forKey: .speakersSkipped)
        speakerModelName = try c.decodeIfPresent(String.self, forKey: .speakerModelName)
        skippedAudio = try? c.decodeIfPresent(SkippedAudio.self, forKey: .skippedAudio)
        audioTrack = try? c.decodeIfPresent(Int32.self, forKey: .audioTrack)
        let unsure = try? c.decodeIfPresent(Bool.self, forKey: .hasUnsureTrack)
        isLanguageConfirmed = c.contains(.isLanguageConfirmed) ? (try? c.decode(Bool.self, forKey: .isLanguageConfirmed)) ?? false : nil
        // Each of the three says some audio may have gone unheard, so one that can't be read still says it.
        let unreadable = (c.contains(.skippedAudio) && skippedAudio == nil) || (c.contains(.audioTrack) && audioTrack == nil)
            || (c.contains(.hasUnsureTrack) && unsure == nil)
        hasUnsureTrack = unreadable ? true : unsure
        mediaTimecode = try c.decodeIfPresent(Double.self, forKey: .mediaTimecode)
        staleAfterTrim = try? c.decodeIfPresent([TrimStalePart].self, forKey: .staleAfterTrim)
    }

    public var text: String {
        ScriptSpacing.joined(segments.lazy.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) })
    }

    /// Whether `text` has at least `count` characters, without building it: stops at the segment that gets there.
    public func textHasAtLeast(characters count: Int) -> Bool {
        var total = 0
        var last = ""
        for segment in segments {
            let body = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            total += ScriptSpacing.separator(between: last, and: body).count + body.count
            last = body
            if total >= count { return true }
        }
        return count <= 0
    }

    /// Words of spoken text, counted the way the inspector and the library statistics count them.
    public var wordCount: Int {
        segments.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
    }

    /// What the LLM features send. Diarized transcripts keep their speaker labels — prompts ask
    /// who said what, and `text` alone flattens that away. Falls back to `text` without speakers.
    public var promptText: String {
        guard segments.contains(where: { $0.speaker?.isEmpty == false }) else { return text }
        var lines: [String] = []
        var lastSpeaker: String?
        for segment in segments {
            let body = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            let speaker = segment.speaker?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let speaker, !speaker.isEmpty, speaker != lastSpeaker {
                lines.append("\(speaker): \(body)")
                lastSpeaker = speaker
            } else {
                lines.append(body)
            }
        }
        return lines.joined(separator: "\n")
    }
}
