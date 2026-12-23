import Foundation

public enum TranscriptionTask: String, Codable, Sendable, CaseIterable {
    case transcribe
    case translate
}

public struct TranscriptionOptions: Sendable, Codable {
    public var model: String?
    public var language: String?
    public var task: TranscriptionTask

    /// Forced on when ``diarize`` is set, since speaker alignment needs word boundaries.
    public var wordTimestamps: Bool
    public var verbose: Bool

    /// Free-form text that biases the decoder toward specific words (proper nouns, jargon).
    /// Whisper truncates internally to ~111 tokens, so keep this short.
    public var initialPrompt: String?

    /// When true, run speaker diarization after transcription and tag each segment with a speaker.
    /// Forces `wordTimestamps` on (required for speaker/word alignment).
    public var diarize: Bool

    /// Hint for the diarizer when known. Nil → auto-detect.
    public var expectedSpeakers: Int?

    /// Drops the stock filler Whisper decodes out of silence — see ``HallucinationPhrases``.
    /// Set false to get the engine's output verbatim.
    public var filtersHallucinations: Bool

    /// A meeting's stereo take: the segments your side carries are labelled before sentences are joined,
    /// so a join never crosses from one side to the other. The engine still reads the file it is given.
    public var speakerSides: SpeakerSides?

    /// Whisper's own decode choices; other engines ignore them.
    public var whisperDecoding: WhisperDecoding

    /// Joins the pieces Whisper cuts mid-sentence back into sentences. False keeps the engine's own segments;
    /// other engines are never joined.
    public var mergesSentences: Bool

    /// Takes the dash off segments that start with "- ", see ``LeadingDashes``.
    public var removesLeadingDashes: Bool

    /// Characters a segment may hold before it is split, see ``SegmentLengthLimit``; nil leaves segments as the engine made them.
    public var maximumSegmentLength: Int?

    /// The audio track to read, by its id in the file, as ``AudioTrackList`` lists them; nil reads what a player plays.
    public var audioTrack: Int32?

    /// Has Whisper listen for the language of the file even when ``language`` names one, to fill ``Transcript/isLanguageConfirmed``. The run
    /// decodes in the named one all the same; the check costs a few encoder passes, so a dictation leaves it off.
    public var checksNamedLanguage: Bool

    /// Sends the audio to this online service instead of running ``model`` on this Mac; nil keeps the run on device.
    public var cloud: CloudTranscriptionTarget?

    public init(
        model: String? = nil,
        language: String? = nil,
        task: TranscriptionTask = .transcribe,
        wordTimestamps: Bool = false,
        verbose: Bool = false,
        initialPrompt: String? = nil,
        diarize: Bool = false,
        expectedSpeakers: Int? = nil,
        filtersHallucinations: Bool = true,
        speakerSides: SpeakerSides? = nil,
        whisperDecoding: WhisperDecoding = .standard,
        mergesSentences: Bool = true,
        removesLeadingDashes: Bool = false,
        maximumSegmentLength: Int? = nil,
        audioTrack: Int32? = nil,
        checksNamedLanguage: Bool = false,
        cloud: CloudTranscriptionTarget? = nil
    ) {
        self.model = model
        self.language = language
        self.task = task
        self.wordTimestamps = wordTimestamps || diarize
        self.verbose = verbose
        self.initialPrompt = initialPrompt
        self.diarize = diarize
        self.expectedSpeakers = expectedSpeakers
        self.filtersHallucinations = filtersHallucinations
        self.speakerSides = speakerSides
        self.whisperDecoding = whisperDecoding
        self.mergesSentences = mergesSentences
        self.removesLeadingDashes = removesLeadingDashes
        self.maximumSegmentLength = maximumSegmentLength
        self.audioTrack = audioTrack
        self.checksNamedLanguage = checksNamedLanguage
        self.cloud = cloud
    }

    public static let `default` = TranscriptionOptions()

    /// Everything but `cloud`, whose key store never leaves the process that reads it.
    enum CodingKeys: String, CodingKey {
        case model, language, task, wordTimestamps, verbose, initialPrompt, diarize, expectedSpeakers
        case filtersHallucinations, speakerSides, whisperDecoding, mergesSentences, removesLeadingDashes
        case maximumSegmentLength, audioTrack, checksNamedLanguage
    }
}

public extension TranscriptionOptions {
    /// Whether a run of `model` can check its file for turns in another language after the decode, the
    /// `checkingLanguages` stage: Whisper on a multilingual model, transcribing, with the language left to it.
    func mayCheckLanguages(model: String) -> Bool {
        guard language == nil, task == .transcribe,
              (ModelCatalog.variant(id: model)?.engineID ?? .whisperKit) == .whisperKit else { return false }
        return ModelCatalog.staticCapabilities(forID: model)?.supportedLanguages.isEnglishOnly != true
    }
}
