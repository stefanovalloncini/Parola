import Foundation

public struct Prompt: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public var name: String
    public var instructions: String
    public var isBuiltIn: Bool
    public var version: Int
    public var triggerWords: [String]
    public var useSystemInstructions: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        instructions: String,
        isBuiltIn: Bool = false,
        version: Int = 1,
        triggerWords: [String] = [],
        useSystemInstructions: Bool = true
    ) {
        self.id = id
        self.name = name
        self.instructions = instructions
        self.isBuiltIn = isBuiltIn
        self.version = version
        self.triggerWords = triggerWords
        self.useSystemInstructions = useSystemInstructions
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, instructions, isBuiltIn, version, triggerWords, useSystemInstructions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        instructions = try c.decode(String.self, forKey: .instructions)
        isBuiltIn = try c.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        triggerWords = try c.decodeIfPresent([String].self, forKey: .triggerWords) ?? []
        useSystemInstructions = try c.decodeIfPresent(Bool.self, forKey: .useSystemInstructions) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(instructions, forKey: .instructions)
        try c.encode(isBuiltIn, forKey: .isBuiltIn)
        try c.encode(version, forKey: .version)
        try c.encode(triggerWords, forKey: .triggerWords)
        try c.encode(useSystemInstructions, forKey: .useSystemInstructions)
    }
}

public extension Prompt {
    /// For a prompt that only rewords: a small model asked to turn "quarter to five" into digits often gets them wrong.
    private static let copiesFigures = "Copy every number, time, date, amount and name exactly as it is written: words stay words, digits stay digits."
    private static let copiesFacts = copiesFigures + " Keep every condition, every question, every \"not\" and who does what."

    static let builtIns: [Prompt] = [
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            name: "Cleanup",
            instructions: "Clean up the transcript below. Remove filler words and false starts. Fix obvious transcription errors. Preserve speaker labels and the order of ideas. Don't rephrase, summarize, or change meaning. \(copiesFacts)",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            name: "Translate to English",
            instructions: "Translate the transcript below into natural English. Preserve speaker labels.",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
            name: "Translate to Italian",
            instructions: "Translate the transcript below into natural Italian. Preserve speaker labels.",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: professionalToneID,
            name: "Professional tone",
            instructions: "Rewrite the text below in clear, polite, complete sentences, in the language it is in. Keep the meaning, every condition, every \"not\" and who does what; don't add anything. Start a new paragraph only where the subject changes. \(copiesFigures)",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000005")!,
            name: "Bullet points",
            instructions: "Rewrite the transcript below as a tidy bullet list of the main points. Skip filler and small talk.",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000006")!,
            name: "Action items",
            instructions: "Extract concrete action items from the transcript below. One per line, in the form: '- [who] should [what] [by when, if mentioned]'. Skip items without a clear action.",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000007")!,
            name: "Casual",
            instructions: "Rewrite the text below in a casual, friendly tone, in the language it is in. Use plain everyday words and short sentences instead of stiff ones. Keep the meaning, every condition and who does what; don't add new ideas. \(copiesFigures)",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000008")!,
            name: "Concise",
            instructions: "Rewrite the text below as tightly as possible, in the language it is in. Drop filler words and redundancy, but no fact. Keep the same meaning. No bullet lists. \(copiesFigures)",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000009")!,
            name: "Note",
            instructions: "Rewrite the text below as a short personal note, in the language it is in. Drop greetings, filler and small talk; add nothing and leave out no fact. \(copiesFacts) No salutation, no signature, no bullets unless the speaker explicitly listed items.",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!,
            name: "Code comment",
            instructions: "Rewrite the text below as a single-line code comment, in the language it is in. Drop filler; add nothing and leave out no fact. \(copiesFacts) Lowercase first word unless it's a proper noun. No trailing period.",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!,
            name: "Assistant",
            instructions: "Answer the user's spoken request below. Reply with the answer only — no preamble, no salutation, no closing. Keep it under 2 sentences unless the question genuinely needs more.",
            isBuiltIn: true,
            version: 1,
            triggerWords: ["assistant", "hey assistant"],
            useSystemInstructions: false
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-00000000000C")!,
            name: "Split into paragraphs",
            instructions: "Break the text below into paragraphs by topic, without changing any words.",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-00000000000D")!,
            name: "Highlight key points",
            instructions: "List the key points from the text below, one per line, in the order they appear.",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-00000000000E")!,
            name: "Extract questions",
            instructions: "List every question asked in the text below, one per line, in the order they were asked.",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-00000000000F")!,
            name: "Identify emotions",
            instructions: "Describe the emotional tone of the text below, naming who expressed what and where it shifts.",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000010")!,
            name: "Generate FAQ",
            instructions: "Write a short FAQ covering the questions a reader of the text below would likely have, with concise answers drawn only from the text.",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000011")!,
            name: "Extract statistics",
            instructions: "List every number, measurement, date, and statistic mentioned in the text below, one per line, with enough context to understand each one.",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000012")!,
            name: "Paraphrase",
            instructions: "Rewrite the text below in different words, in the language it is in. Keep the same meaning and level of detail. \(copiesFigures)",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000013")!,
            name: "Create a mind map",
            instructions: "Turn the text below into a Markdown outline, with the central topic as the top heading and supporting ideas nested underneath.",
            isBuiltIn: true,
            version: 1
        ),
        Prompt(
            id: followUpEmailID,
            name: "Follow-up email",
            instructions: "Write a short follow-up email to the people in the meeting transcribed below. The first line is \"Subject:\" and the meeting's topic in a few words, then an empty line, then the email: a greeting, at most one line of thanks, what was decided, each task with who does it and by when, and what is still open. Skip any part the meeting didn't have; if nobody decided anything or took a task, say so in one line and stop. Use only what was said, with no invented names, tasks, dates or decisions and no placeholders. Write in the language of the transcript, as plain text without Markdown.",
            isBuiltIn: true,
            version: 1
        ),
    ]

    /// The Professional tone built-in, which dictation's Email style runs.
    static let professionalToneID = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!

    /// The Follow-up email built-in.
    static let followUpEmailID = UUID(uuidString: "00000000-0000-0000-0000-000000000014")!

    /// Makes one email of the several a long meeting gives, one for each window of its transcript.
    static let followUpEmailMerge = Prompt(
        name: "Follow-up email",
        instructions: "Several emails follow, one for each part of the same meeting. Write one email with the content of all of them: all the decisions, then all the tasks with who does them and by when, then all the points still open, each said once. If a later email changes or settles something, use only the later version. The first line is \"Subject:\" and the meeting's topic in a few words, then an empty line, then one greeting. Leave nothing else out and add nothing. Keep the language of the emails, as plain text without Markdown."
    )

    /// The built-ins offered for a dictation or a selection; Follow-up email reads a whole meeting.
    static let dictationBuiltIns = builtIns.filter { $0.id != followUpEmailID }

    /// What a prompt may not change of the words it is given.
    enum Promise: Sendable, Equatable {
        /// It only rewords, so every number, date, name and address stays.
        case everyFact
        /// It writes in another language, so the numbers stay.
        case numbers(into: String)
        /// It picks, sums up or answers, or someone wrote it to do as they like.
        case nothing
    }

    /// What this prompt may not change.
    var promise: Promise {
        if Self.rewordingIDs.contains(id) { return .everyFact }
        return Self.translatingIDs[id].map { .numbers(into: $0) } ?? .nothing
    }

    // Cleanup, Professional tone, Casual, Concise, Note, Code comment, Split into paragraphs, Paraphrase.
    private static let rewordingIDs = Set([
        "00000000-0000-0000-0000-000000000001",
        "00000000-0000-0000-0000-000000000004",
        "00000000-0000-0000-0000-000000000007",
        "00000000-0000-0000-0000-000000000008",
        "00000000-0000-0000-0000-000000000009",
        "00000000-0000-0000-0000-00000000000A",
        "00000000-0000-0000-0000-00000000000C",
        "00000000-0000-0000-0000-000000000012",
    ].compactMap(UUID.init(uuidString:)))

    // Translate to English, Translate to Italian.
    private static let translatingIDs = [
        UUID(uuidString: "00000000-0000-0000-0000-000000000002")!: "en",
        UUID(uuidString: "00000000-0000-0000-0000-000000000003")!: "it",
    ]

    /// Built-ins that answer briefly whatever the input's length; every other prompt,
    /// user prompts included, may answer at the length of what it was given.
    var answerLength: AnswerLength {
        Self.briefAnswerIDs.contains(id) ? .brief : .asLongAsInput
    }

    // Bullet points, Action items, Highlight key points, Extract questions, Extract statistics, Follow-up email.
    private static let briefAnswerIDs = Set([
        "00000000-0000-0000-0000-000000000005",
        "00000000-0000-0000-0000-000000000006",
        "00000000-0000-0000-0000-00000000000D",
        "00000000-0000-0000-0000-00000000000E",
        "00000000-0000-0000-0000-000000000011",
        "00000000-0000-0000-0000-000000000014",
    ].compactMap(UUID.init(uuidString:)))
}
