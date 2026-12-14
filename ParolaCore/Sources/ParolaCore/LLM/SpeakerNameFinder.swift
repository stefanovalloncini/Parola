import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

/// One transcript to read for names: which speakers may take one, and the guests a name may belong to.
public struct SpeakerNameRequest: Sendable {
    public var transcript: Transcript
    public var unnamed: Set<String>
    public var guests: [SpeakerCandidate]
    public var dismissed: [DismissedSpeakerName]

    public init(
        transcript: Transcript, unnamed: Set<String>, guests: [SpeakerCandidate] = [], dismissed: [DismissedSpeakerName] = []
    ) {
        self.transcript = transcript
        self.unnamed = unnamed
        self.guests = guests
        self.dismissed = dismissed
    }
}

/// Reads a transcript for the names its speakers give away, a window at a time, and keeps only what
/// ``SpeakerNameCheck`` finds in the transcript itself.
public actor SpeakerNameFinder {
    /// Runs one call to the model; the caller can hold it back or run it again.
    public typealias Turn = @Sendable (@escaping @Sendable () async throws -> [SpeakerNameClaim]) async throws -> [SpeakerNameClaim]

    private let budget: TokenBudget
    private let features: FeatureSet
    /// nil means Apple's on-device model, which answers in Generable form.
    private let makeModel: (@Sendable (String?) async throws -> any LanguageModel)?

    public init(budget: TokenBudget = .onDevice, features: FeatureSet = .resolve()) {
        self.budget = budget
        self.features = features
        self.makeModel = nil
    }

    /// Reads with the model `makeModel` builds for the instructions it is handed; `budget` is that model's.
    public init(
        budget: TokenBudget,
        features: FeatureSet = .resolve(),
        makeModel: @escaping @Sendable (String?) async throws -> any LanguageModel
    ) {
        self.budget = budget
        self.features = features
        self.makeModel = makeModel
    }

    public func suggestions(for request: SpeakerNameRequest, turn: Turn? = nil) async throws -> [SpeakerNameSuggestion] {
        try features.require(.ai)
        guard !request.unnamed.isEmpty else { return [] }
        #if canImport(FoundationModels)
        if makeModel == nil,
           #available(macOS 26.0, iOS 26.0, visionOS 26.0, *),
           !(await LanguageModelFactory.onDeviceIsMocked()) {
            try LanguageModelFactory.requireOnDevice()
            return try await read(request, turn: turn) { prompt in try await Self.askStructured(prompt) }
        }
        #endif
        let model: any LanguageModel
        if let makeModel {
            model = try await makeModel(Self.instructions)
        } else {
            model = try await LanguageModelFactory.makeOnDevice(instructions: Self.instructions)
        }
        return try await suggestions(for: request, model: model, turn: turn)
    }

    public func suggestions(
        for request: SpeakerNameRequest, model: any LanguageModel, turn: Turn? = nil
    ) async throws -> [SpeakerNameSuggestion] {
        try features.require(.ai)
        guard !request.unnamed.isEmpty else { return [] }
        return try await read(request, turn: turn) { prompt in
            Self.parse(try await model.respond(to: prompt))
        }
    }

    private func read(
        _ request: SpeakerNameRequest, turn: Turn?, ask: @escaping @Sendable (String) async throws -> [SpeakerNameClaim]
    ) async throws -> [SpeakerNameSuggestion] {
        let unnamed = request.unnamed
        let windows = await TranscriptWindows.split(
            request.transcript,
            budget: budget,
            instructions: Self.instructions,
            line: Self.line(for:),
            render: { Self.prompt(for: $0, unnamed: unnamed) }
        )
        var claims: [SpeakerNameClaim] = []
        for window in windows {
            try Task.checkCancellation()
            let prompt = window.text
            let call: @Sendable () async throws -> [SpeakerNameClaim] = {
                do {
                    return try await ask(prompt)
                } catch where LanguageModelFactory.isDeclined(error) {
                    ParolaLog.notice(.ai, "speaker names declined for one window", [.error: .error(error)])
                    return []
                }
            }
            if let turn {
                claims += try await turn(call)
            } else {
                claims += try await call()
            }
        }
        try Task.checkCancellation()
        return SpeakerNameCheck.check(
            claims, in: request.transcript, unnamed: unnamed, guests: request.guests, dismissed: request.dismissed
        )
    }

    // MARK: - The prompt

    private static let rules = """
    You find the names of speakers in a transcript. Each line starts with its speaker's label. A name counts only when:
    - introduction: the speaker says their own name, as in "I'm Anna", "my name is Anna", "this is Anna", "sono Anna", "mi chiamo Anna", "ich bin Anna", "ich heiße Anna", "soy Anna", "me llamo Anna", "je suis Anna", "je m'appelle Anna";
    - address: another speaker calls them by name, as in "Anna, what do you think?", and they speak next. The name then belongs to the speaker of the next line, the one who answers, never to the one who calls.
    A name only mentioned, as in "I spoke to Anna yesterday", counts for nothing. Never guess.
    """

    static let instructions = rules + """

    Reply with only a JSON array, one object per name found: {"speaker": the label of the speaker who has the name, written as before the colon, such as "Speaker 2", "name": the name as it is said, "kind": "introduction" or "address", "line": the line that says it, copied exactly}. Reply [] when no name is given away.
    """

    static func line(for segment: TranscriptSegment) -> String? {
        let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let speaker = segment.speaker?.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(speaker.flatMap { $0.isEmpty ? nil : $0 } ?? "?"): \(text)\n"
    }

    static func prompt(for transcript: Transcript, unnamed: Set<String>) -> String {
        let order = transcript.uniqueSpeakers
        let listed = order.filter(unnamed.contains)
        return "Speakers with no name yet: \(listed.joined(separator: ", "))\n\nTranscript:\n"
            + transcript.segments.compactMap(line(for:)).joined()
    }

    // MARK: - Reading the answer

    /// The claims in a reply, through the prose, code fences, wrapping object or trailing comma a model adds.
    static func parse(_ reply: String) -> [SpeakerNameClaim] {
        let text = reply.replacingOccurrences(of: "```[A-Za-z]*", with: "", options: .regularExpression)
        for candidate in jsonCandidates(in: text) {
            guard let value = decode(candidate) else { continue }
            return objects(in: value).compactMap(claim(from:))
        }
        return []
    }

    private static func jsonCandidates(in text: String) -> [String] {
        var found: [String] = []
        for (open, close) in [("[", "]"), ("{", "}")] {
            guard let start = text.firstIndex(of: Character(open)), let end = text.lastIndex(of: Character(close)), start < end else {
                continue
            }
            found.append(String(text[start...end]))
        }
        return found.sorted { $0.count > $1.count }
    }

    private static func decode(_ json: String) -> Any? {
        let tidy = json.replacingOccurrences(of: #",\s*([\]}])"#, with: "$1", options: .regularExpression)
        return try? JSONSerialization.jsonObject(with: Data(tidy.utf8))
    }

    private static func objects(in value: Any) -> [[String: Any]] {
        if let list = value as? [Any] { return list.compactMap { $0 as? [String: Any] } }
        guard let object = value as? [String: Any] else { return [] }
        if let list = object.values.first(where: { $0 is [Any] }) { return objects(in: list) }
        return [object]
    }

    private static func claim(from object: [String: Any]) -> SpeakerNameClaim? {
        var fields: [String: String] = [:]
        for (key, value) in object {
            guard let text = value as? String else { continue }
            fields[key.lowercased().replacingOccurrences(of: "_", with: "")] = text
        }
        func field(_ keys: String...) -> String? { keys.lazy.compactMap { fields[$0] }.first }
        guard let label = field("speaker", "label", "speakerlabel"),
              let name = field("name", "speakername"),
              let line = field("line", "quote", "text"),
              let evidence = evidence(field("kind", "type", "evidence", "how")) else { return nil }
        return SpeakerNameClaim(label: label, name: name, line: line, evidence: evidence)
    }

    private static func evidence(_ kind: String?) -> SpeakerNameSuggestion.Evidence? {
        guard let kind = kind?.lowercased() else { return nil }
        if kind.contains("intro") { return .introduction }
        if kind.contains("address") || kind.contains("call") { return .address }
        return nil
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
    private static func askStructured(_ prompt: String) async throws -> [SpeakerNameClaim] {
        let session = LanguageModelSession(instructions: structuredInstructions)
        let response = try await session.respond(to: prompt, generating: GenerableSpeakerNames.self)
        return response.content.names.map {
            SpeakerNameClaim(label: $0.speaker, name: $0.name, line: $0.line, evidence: $0.kind.evidence)
        }
    }

    static let structuredInstructions = rules + " Leave the list empty when no name is given away."
    #endif
}

#if canImport(FoundationModels)
@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@Generable
struct GenerableSpeakerNames: Sendable {
    @Guide(description: "One entry per name a speaker gives away; empty when none is.")
    var names: [GenerableSpeakerName]
}

@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@Generable
struct GenerableSpeakerName: Sendable {
    @Guide(description: "The label of the speaker the name belongs to, as the transcript writes it: for an introduction the one who says it, for an address the one who answers next.")
    var speaker: String

    @Guide(description: "The name as the line says it.")
    var name: String

    var kind: GenerableNameEvidence

    @Guide(description: "The line that says the name, copied exactly from the transcript.")
    var line: String
}

@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@Generable
enum GenerableNameEvidence: Sendable {
    case introduction
    case address

    var evidence: SpeakerNameSuggestion.Evidence {
        switch self {
        case .introduction: .introduction
        case .address: .address
        }
    }
}
#endif
