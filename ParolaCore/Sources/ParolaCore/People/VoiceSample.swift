import Foundation

/// One stretch of a person's voice as the speaker model hears it: the embedding, how much speech it came from and
/// where it was taken. The embedding is stored as packed 32-bit floats, not as a list of decimals.
public struct VoiceSample: Codable, Sendable, Hashable {
    /// The speaker model every sample is made with. A file made with another model is not read.
    public static let currentModel = "wespeaker_v2"
    /// How many numbers that model gives for a voice.
    public static let dimension = 256

    public var embedding: [Float]
    public var seconds: Double
    public var entryID: String
    /// The label the speaker had when the sample was taken, for reading only: samples are found by entry and person.
    public var speaker: String
    public var source: VoiceSource
    public var model: String
    public var date: Date

    public init(
        embedding: [Float], seconds: Double, entryID: String, speaker: String, source: VoiceSource,
        model: String = VoiceSample.currentModel, date: Date = Date()
    ) {
        self.embedding = embedding
        self.seconds = seconds
        self.entryID = entryID
        self.speaker = speaker
        self.source = source
        self.model = model
        self.date = date
    }

    private enum CodingKeys: String, CodingKey {
        case embedding, seconds, entryID, speaker, source, model, date
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        embedding = try Self.floats(from: c.decode(Data.self, forKey: .embedding))
        seconds = try c.decode(Double.self, forKey: .seconds)
        entryID = try c.decode(String.self, forKey: .entryID)
        speaker = try c.decode(String.self, forKey: .speaker)
        source = try c.decode(VoiceSource.self, forKey: .source)
        model = try c.decode(String.self, forKey: .model)
        date = try c.decode(Date.self, forKey: .date)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.bytes(of: embedding), forKey: .embedding)
        try c.encode(seconds, forKey: .seconds)
        try c.encode(entryID, forKey: .entryID)
        try c.encode(speaker, forKey: .speaker)
        try c.encode(source, forKey: .source)
        try c.encode(model, forKey: .model)
        try c.encode(date, forKey: .date)
    }

    static func bytes(of floats: [Float]) -> Data {
        var data = Data(capacity: floats.count * 4)
        for value in floats {
            withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    static func floats(from data: Data) throws -> [Float] {
        guard data.count % 4 == 0 else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "embedding bytes"))
        }
        return stride(from: 0, to: data.count, by: 4).map { offset in
            let bits = data[data.startIndex + offset..<data.startIndex + offset + 4]
                .reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            return Float(bitPattern: bits)
        }
    }
}

/// Where a voice sample was heard: a file brought in, the far side of a two-channel meeting, or a recording made in a
/// room or on the microphone. For matching only two kinds differ: the far side of a meeting, and everything else.
public enum VoiceSource: String, Codable, Sendable, Hashable {
    case file
    case farSide
    case room

    var isFarSide: Bool { self == .farSide }
}

/// A person an entry named by voice, kept beside the transcript so Not Them can put the old label back.
public struct NamedByVoice: Codable, Sendable, Hashable {
    public var similarity: Float
    public var date: Date
    public var previousSpeaker: String

    public init(similarity: Float, date: Date, previousSpeaker: String) {
        self.similarity = similarity
        self.date = date
        self.previousSpeaker = previousSpeaker
    }
}

/// What voice recognition knows about one entry: the people it named by voice, keyed by person (a person appears at
/// most once in an entry, so renaming the person or the label changes nothing here), and the people the user said
/// are not in it.
public struct EntryVoiceState: Codable, Sendable, Hashable {
    public var named: [UUID: NamedByVoice]
    public var rejected: Set<UUID>

    public init(named: [UUID: NamedByVoice] = [:], rejected: Set<UUID> = []) {
        self.named = named
        self.rejected = rejected
    }

    var isEmpty: Bool { named.isEmpty && rejected.isEmpty }

    private enum CodingKeys: String, CodingKey {
        case named, rejected
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let stored = try c.decode([String: NamedByVoice].self, forKey: .named)
        named = Dictionary(uniqueKeysWithValues: stored.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
        rejected = try c.decode(Set<UUID>.self, forKey: .rejected)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Dictionary(uniqueKeysWithValues: named.map { ($0.key.uuidString, $0.value) }), forKey: .named)
        try c.encode(rejected, forKey: .rejected)
    }
}
