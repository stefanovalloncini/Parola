import Foundation

public struct Prompt: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public var name: String
    public var instructions: String
    public var isBuiltIn: Bool
    public var version: Int
    public var triggerWords: [String]
    public var useSystemInstructions: Bool
    /// What it may not change of the words it is given; only a built-in promises anything.
    public private(set) var promise: Promise
    /// Its last line once the text's language is known, with %@ for the name of that language.
    private let languageLine: String?

    public enum Promise: Sendable, Hashable {
        /// It only rewords, so every number, date, name and address stays.
        case everyFact
        /// It writes the text anew and may shorten it, but states nothing that wasn't there.
        case nothingNew
        /// It writes in another language, so the numbers stay.
        case numbers(into: String)
        /// It picks, sums up or answers, or someone wrote it to do as they like.
        case nothing
    }

    public init(
        id: UUID = UUID(),
        name: String,
        instructions: String,
        isBuiltIn: Bool = false,
        version: Int = 1,
        triggerWords: [String] = [],
        useSystemInstructions: Bool = true
    ) {
        self.init(
            id: id, name: name, instructions: instructions, isBuiltIn: isBuiltIn, version: version, triggerWords: triggerWords,
            useSystemInstructions: useSystemInstructions, promise: .nothing
        )
    }

    private init(
        id: UUID, name: String, instructions: String, isBuiltIn: Bool, version: Int = 1, triggerWords: [String] = [],
        useSystemInstructions: Bool = true, promise: Promise, languageLine: String? = nil
    ) {
        self.id = id
        self.name = name
        self.instructions = instructions
        self.isBuiltIn = isBuiltIn
        self.version = version
        self.triggerWords = triggerWords
        self.useSystemInstructions = useSystemInstructions
        self.promise = promise
        self.languageLine = languageLine ?? (promise == .everyFact ? "The text is in %@. Write in %@." : nil)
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
        promise = .nothing
        languageLine = nil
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
    private static let addsNone = copiesFigures + " Add no date, currency or name that isn't there."
    private static let copiesFacts = copiesFigures + " Keep every condition, every question, every \"not\" and who does what."

    static let builtIns: [Prompt] = [
        Prompt(
            id: cleanupID,
            name: "Cleanup",
            instructions: "Clean up the transcript below. Remove filler words and false starts. Fix obvious transcription errors. Preserve speaker labels and the order of ideas. Don't rephrase, summarize, or change meaning. \(copiesFacts)",
            isBuiltIn: true,
            version: 1,
            promise: .everyFact
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            name: "Translate to English",
            instructions: "Translate the transcript below into natural English. Preserve speaker labels.",
            isBuiltIn: true,
            version: 1,
            promise: .numbers(into: "en")
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
            name: "Translate to Italian",
            instructions: "Translate the transcript below into natural Italian. Preserve speaker labels.",
            isBuiltIn: true,
            version: 1,
            promise: .numbers(into: "it")
        ),
        Prompt(
            id: professionalToneID,
            name: "Professional tone",
            instructions: "Rewrite the transcript below in a professional, clear tone suitable for an email or memo. Keep the structure short. \(addsNone)",
            isBuiltIn: true,
            version: 1,
            promise: .nothingNew,
            languageLine: "Reword it freely, in professional %@."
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
            id: casualID,
            name: "Casual",
            instructions: "Rewrite the text below in a casual, friendly tone. Keep the meaning intact but use plain everyday words and short sentences. Don't add new ideas. \(addsNone)",
            isBuiltIn: true,
            version: 1,
            promise: .nothingNew,
            languageLine: "Reword it freely, in everyday %@."
        ),
        Prompt(
            id: conciseID,
            name: "Concise",
            instructions: "Rewrite the text below as tightly as possible. Drop filler words and redundancy. Keep the same meaning. No bullet lists. \(addsNone)",
            isBuiltIn: true,
            version: 1,
            promise: .nothingNew,
            languageLine: "Reword it freely, in %@."
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000009")!,
            name: "Note",
            instructions: "Rewrite the text below as a short personal note, in the language it is in. Drop greetings, filler and small talk; add nothing and leave out no fact. \(copiesFacts) No salutation, no signature, no bullets unless the speaker explicitly listed items.",
            isBuiltIn: true,
            version: 1,
            promise: .everyFact
        ),
        Prompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!,
            name: "Code comment",
            instructions: "Rewrite the text below as a single-line code comment, in the language it is in. Drop filler; add nothing and leave out no fact. \(copiesFacts) Lowercase first word unless it's a proper noun. No trailing period.",
            isBuiltIn: true,
            version: 1,
            promise: .everyFact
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
            id: splitID,
            name: "Split into paragraphs",
            instructions: "Break the text below into paragraphs by topic, without changing any words.",
            isBuiltIn: true,
            version: 1,
            promise: .everyFact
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
            id: paraphraseID,
            name: "Paraphrase",
            instructions: "Rewrite the text below in different words, keeping the same meaning and level of detail. \(addsNone)",
            isBuiltIn: true,
            version: 1,
            promise: .nothingNew,
            languageLine: "Say everything else in other words, in %@."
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

    /// Dictation's Email style, by the id of Professional tone, and its Message style, by the id of Casual. A style, an app's row and a site's rule
    /// were saved with those ids when dictation still ran the same prompts as a transcript.
    static let email = Prompt(id: professionalToneID, name: "Email", instructions: "Rewrite the text below in clear, polite, complete sentences, in the language it is in; don't add anything. Start a new paragraph only where the subject changes. \(copiesFacts)", isBuiltIn: true, promise: .everyFact)
    static let message = Prompt(id: casualID, name: "Message", instructions: "Rewrite the text below in a casual, friendly tone, in the language it is in. Use plain everyday words and short sentences instead of stiff ones; don't add new ideas. \(copiesFacts)", isBuiltIn: true, promise: .everyFact)
    private static let dictationConcise = Prompt(id: conciseID, name: "Concise", instructions: "Rewrite the text below as tightly as possible, in the language it is in. Drop filler words and redundancy, but no fact. Keep the same meaning. No bullet lists. \(copiesFigures)", isBuiltIn: true, promise: .everyFact)
    private static let dictationParaphrase = Prompt(id: paraphraseID, name: "Paraphrase", instructions: "Rewrite the text below in different words, in the language it is in. Keep the same meaning and level of detail. \(copiesFigures)", isBuiltIn: true, promise: .everyFact)

    private static let professionalToneID = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!
    private static let casualID = UUID(uuidString: "00000000-0000-0000-0000-000000000007")!
    private static let conciseID = UUID(uuidString: "00000000-0000-0000-0000-000000000008")!
    private static let paraphraseID = UUID(uuidString: "00000000-0000-0000-0000-000000000012")!
    private static let cleanupID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private static let splitID = UUID(uuidString: "00000000-0000-0000-0000-00000000000C")!

    /// The Follow-up email built-in.
    static let followUpEmailID = UUID(uuidString: "00000000-0000-0000-0000-000000000014")!

    /// Makes one email of the several a long meeting gives, one for each window of its transcript.
    static let followUpEmailMerge = Prompt(
        name: "Follow-up email",
        instructions: "Several emails follow, one for each part of the same meeting. Write one email with the content of all of them: all the decisions, then all the tasks with who does them and by when, then all the points still open, each said once. If a later email changes or settles something, use only the later version. The first line is \"Subject:\" and the meeting's topic in a few words, then an empty line, then one greeting. Leave nothing else out and add nothing. Keep the language of the emails, as plain text without Markdown."
    )

    /// The built-ins offered for a selection; Follow-up email reads a whole meeting.
    static let selectionBuiltIns = builtIns.filter { $0.id != followUpEmailID }

    /// The built-ins a dictation can run. Nobody reads a dictation again before it goes in, so those that rewrite a transcript have a version here
    /// that keeps to the words that were said.
    static let dictationBuiltIns = {
        let versions = [email, message, dictationConcise, dictationParaphrase]
        return selectionBuiltIns.map { prompt in versions.first { $0.id == prompt.id } ?? prompt }
    }()

    /// The same prompt with the language of its text named: a small model told what to do in English tends to answer in English.
    func naming(language: String?) -> Prompt {
        guard let languageLine, let language, let name = Locale(identifier: "en").localizedString(forLanguageCode: language) else { return self }
        var copy = self
        copy.instructions += "\n\n" + languageLine.replacingOccurrences(of: "%@", with: name)
        return copy
    }

    /// The same for a transcript. Cleanup and Split into paragraphs keep each line of a meeting in two languages in its own.
    internal func namingLanguage(of transcript: Transcript) -> Prompt {
        guard id != Self.cleanupID, id != Self.splitID else { return self }
        let language = StatedFacts.language(of: String(transcript.text.prefix(2000)), expecting: transcript.language)
        return promise == .everyFact && language == "en" ? self : naming(language: language)
    }

    /// The same prompt after a reply that got something wrong.
    package func asked(againAfter missing: [String], madeUp: [String], bendsMarks: Bool = false) -> Prompt {
        func list(_ words: [String]) -> String { words.map { "\"\($0)\"" }.joined(separator: ", ") }
        var lines = ["An earlier reply was wrong."]
        if !missing.isEmpty { lines.append("It changed or left out \(list(missing)): write each of these exactly like that.") }
        if !madeUp.isEmpty { lines.append("It wrote \(list(madeUp)), which the text doesn't say: don't write that.") }
        if bendsMarks { lines.append("It didn't keep every mark: copy each one once, exactly as it is.") }
        var copy = self
        copy.instructions += "\n\n" + lines.joined(separator: " ")
        return copy
    }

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
