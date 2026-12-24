import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

public actor SummaryService {
    public enum FailureReason: LocalizedError, CustomStringConvertible, Sendable {
        case modelError(any Error)

        public var description: String {
            switch self {
            case .modelError(let error): return "Summary failed: \(error.localizedDescription)"
            }
        }

        public var errorDescription: String? { description }
    }

    private let budget: TokenBudget
    private let features: FeatureSet
    /// nil means Apple's on-device model, the only path that can answer in Generable form.
    private let makeModel: (@Sendable (String?) async throws -> any LanguageModel)?
    private let makeTagger: @Sendable (_ language: String) -> WordTagger?
    private let lookupLimit: Duration

    /// A transcript over the budget is summarised per time-window and reduced.
    public init(budget: TokenBudget = .onDevice, features: FeatureSet = .resolve()) {
        self.budget = budget
        self.features = features
        self.makeModel = nil
        makeTagger = WordTagger.system
        lookupLimit = WordLookup.limit
    }

    /// Summarises through the model `makeModel` builds for the instructions it is handed, instead
    /// of Apple's on-device model. `budget` is that model's, so the windows match what it can take.
    public init(
        budget: TokenBudget,
        features: FeatureSet = .resolve(),
        makeModel: @escaping @Sendable (String?) async throws -> any LanguageModel
    ) {
        self.init(budget: budget, features: features, makeTagger: WordTagger.system, makeModel: makeModel)
    }

    init(
        budget: TokenBudget,
        features: FeatureSet,
        makeTagger: @escaping @Sendable (_ language: String) -> WordTagger?,
        lookupLimit: Duration = WordLookup.limit,
        makeModel: @escaping @Sendable (String?) async throws -> any LanguageModel
    ) {
        self.budget = budget
        self.features = features
        self.makeModel = makeModel
        self.makeTagger = makeTagger
        self.lookupLimit = lookupLimit
    }

    public func summarise(_ transcript: Transcript) async throws -> Summary {
        try await summarise(transcript, options: .default)
    }

    public func summarise(_ transcript: Transcript, options: SummaryOptions) async throws -> Summary {
        try features.require(.ai)
        #if canImport(FoundationModels)
        if makeModel == nil,
           #available(macOS 26.0, iOS 26.0, visionOS 26.0, *),
           !(await LanguageModelFactory.onDeviceIsMocked()) {
            return try await summariseStructured(transcript, options: options)
        }
        #endif
        return try await summariseText(transcript, options: options)
    }

    public func summarise(_ transcript: Transcript, model: any LanguageModel) async throws -> Summary {
        try features.require(.ai)
        return try await summariseText(transcript, options: .default) { _ in model }
    }

    /// The text path names the language the transcript is written in when no output language was picked: a small
    /// model otherwise answers an Italian transcript in English. The text decides, not the tag, which a translated run
    /// leaves on the spoken language.
    static func namingLanguage(_ options: SummaryOptions, of transcript: Transcript) -> SummaryOptions {
        guard options.outputLanguage == nil, let code = TextLanguageGuess.dominantLanguage(of: transcript.segments) else { return options }
        var named = options
        named.outputLanguage = code
        return named
    }

    /// How a path puts its two questions: about a stretch of the transcript, and about the notes of a meeting's parts.
    private struct Asks: Sendable {
        /// What every question carries besides its prompt: the instructions, and the form an answer has to fill in.
        let overhead: String
        let part: @Sendable (String) async throws -> SummaryDraft
        let outcome: @Sendable (String) async throws -> MeetingOutcome
        let lookup: WordLookup
    }

    private func summarise(_ transcript: Transcript, options: SummaryOptions, asks: Asks) async throws -> Summary {
        var (draft, leftOut) = try await draftInWindows(transcript, options: options, asks: asks)
        // A model can write action items it was told to leave out, so the option decides on every path.
        if !options.actionItems { draft.actionItems = [] }
        if SummaryService.isBrief(transcript) {
            draft.chapters = []
            draft.actionItems = SummaryService.withoutInventions(draft, from: transcript)
        }
        draft.chapters.sort { $0.start < $1.start }
        if let end = transcript.segments.map(\.end).max() {
            draft.chapters.removeAll { $0.start > end }
        }
        return Summary(
            text: options.style == .meeting ? MeetingSummary.text(of: draft, language: options.outputLanguage) : draft.text,
            chapters: draft.chapters,
            actionItems: draft.actionItems,
            leftOut: leftOut
        )
    }

    private func draftInWindows(
        _ transcript: Transcript,
        options: SummaryOptions,
        asks: Asks
    ) async throws -> (draft: SummaryDraft, leftOut: [Range<Double>]) {
        let windows = await SummaryService.windows(for: transcript, budget: budget, instructions: asks.overhead, options: options)
        let pieces = windows.count > 1 ? windows.map(\.transcript) : [transcript]
        let parts = TranscriptWindows.parts(of: windows, in: transcript)
        var drafts: [SummaryDraft] = []
        var leftOut: [Range<Double>] = []
        var failure: (any Error)?
        func draft(of piece: Transcript, part: TranscriptWindows.Part?) async throws -> SummaryDraft {
            var draft = try await SummaryService.asking(asks.part, SummaryService.buildPrompt(for: piece, options: options, part: part))
            draft.chapters = ChapterLines.settled(draft.chapters, on: piece.segments)
            return draft
        }
        for (index, piece) in pieces.enumerated() {
            let part = pieces.count > 1 ? parts[index] : nil
            do {
                drafts.append(try await draft(of: piece, part: part))
            } catch where SummaryService.gaveNoSummary(error) {
                failure = error
                // Half of a refused part usually holds nothing the model minds, and half of one it ran on about needs a shorter answer.
                for half in SummaryService.halves(of: piece) {
                    do {
                        drafts.append(try await draft(of: half, part: part))
                    } catch where SummaryService.gaveNoSummary(error) {
                        if let start = half.segments.first?.start, let end = half.segments.map(\.end).max(), end > start {
                            leftOut.append(start..<end)
                        }
                    }
                }
                // Each such answer takes minutes, and a model that runs on from the start does so with every part.
                if drafts.isEmpty, SummaryService.ranOn(error) { throw error }
            }
        }
        if let failure, drafts.isEmpty { throw failure }
        if drafts.count == 1 {
            let isWhole = pieces.count == 1 && leftOut.isEmpty
            return (isWhole ? MeetingSummary.readWhole(drafts[0]) : drafts[0], leftOut)
        }
        var whole: SummaryDraft
        do {
            if options.style == .meeting {
                let topics = MeetingSummary.Topics(of: drafts, speakers: transcript.uniqueSpeakers, language: options.outputLanguage)
                whole = try await joinNotes(drafts, topics: topics, asks: asks)
            } else {
                whole = try await reduce(drafts, asks: asks)
            }
        } catch {
            try Task.checkCancellation()
            ParolaLog.notice(.ai, "the parts of the summary could not be joined, keeping them one after the other", [.count: .int(drafts.count)])
            whole = SummaryDraft(text: drafts.map(\.text).joined(separator: "\n\n"))
        }
        whole.chapters = SummaryService.thinChapters(
            SummaryService.mergeChapters(drafts.flatMap(\.chapters)),
            end: transcript.segments.map(\.end).max() ?? 0
        )
        if options.style != .meeting {
            whole.actionItems = SummaryService.mergeActionItems(drafts.flatMap(\.actionItems) + whole.actionItems)
        }
        return (whole, leftOut)
    }

    /// Apple's model can refuse a part and answer the same one a moment later, so a refusal counts once it is given this often.
    /// The same goes for an answer that ran on until the window was full or the reply was cut off: the prompt was measured to leave it room.
    static let refusalsTaken = 2

    private static func asking<Reply>(_ respond: @Sendable (String) async throws -> Reply, _ prompt: String) async throws -> Reply {
        for attempt in 1..<refusalsTaken {
            do {
                return try await respond(prompt)
            } catch where gaveNoSummary(error) {
                try Task.checkCancellation()
                ParolaLog.notice(.ai, "a part of the summary was refused or ran on, asking again", [.count: .int(attempt)])
            }
        }
        return try await respond(prompt)
    }

    static func isRefusal(_ error: any Error) -> Bool {
        if case FailureReason.modelError(let underlying) = error { return LanguageModelFactory.isDeclined(underlying) }
        return LanguageModelFactory.isDeclined(error)
    }

    private static func ranOn(_ error: any Error) -> Bool {
        if case FailureReason.modelError(let underlying) = error { return ranOn(underlying) }
        return error is ReplyCutOff || LanguageModelFactory.isContextOverflow(error)
    }

    /// The model was there and answered, but not with a summary: worth asking again, and then worth going on without that part.
    private static func gaveNoSummary(_ error: any Error) -> Bool {
        isRefusal(error) || ranOn(error)
    }

    private static func halves(of transcript: Transcript) -> [Transcript] {
        guard transcript.segments.count > 1 else { return [transcript] }
        let middle = transcript.segments.count / 2
        return [Array(transcript.segments[..<middle]), Array(transcript.segments[middle...])].map { segments in
            var half = transcript
            half.segments = segments
            return half
        }
    }

    /// One reduce call when the parts fit together, otherwise each half is reduced first.
    private func reduce(_ drafts: [SummaryDraft], asks: Asks) async throws -> SummaryDraft {
        let prompt = SummaryService.buildReducePrompt(drafts.map(\.text))
        let limit = await TranscriptWindows.inputLimit(budget: budget, instructions: asks.overhead, answer: .brief)
        guard drafts.count > 2, !(await budget.fits(prompt, within: limit)) else {
            return try await SummaryService.asking(asks.part, prompt)
        }
        let middle = drafts.count / 2
        let head = try await reduce(Array(drafts[..<middle]), asks: asks)
        let tail = try await reduce(Array(drafts[middle...]), asks: asks)
        let joined = try await SummaryService.asking(asks.part, SummaryService.buildReducePrompt([head.text, tail.text]))
        return SummaryDraft(
            text: joined.text,
            actionItems: SummaryService.mergeActionItems(head.actionItems + tail.actionItems + joined.actionItems)
        )
    }

    /// A meeting's parts put together. The model writes the opening lines and names the notes a later decision overtakes; every
    /// other decision and open point and every action item stays as it was taken, with its owner and date.
    private func joinNotes(_ drafts: [SummaryDraft], topics: MeetingSummary.Topics, asks: Asks) async throws -> SummaryDraft {
        let limit = await TranscriptWindows.inputLimit(budget: budget, instructions: asks.overhead, answer: .brief)
        var prompt = MeetingSummary.outcomePrompt(drafts)
        let fits = await budget.fits(prompt, within: limit)
        if !fits, drafts.count > 2 {
            let middle = drafts.count / 2
            let head = try await joinNotes(Array(drafts[..<middle]), topics: topics, asks: asks)
            let tail = try await joinNotes(Array(drafts[middle...]), topics: topics, asks: asks)
            return try await joinNotes([head, tail], topics: topics, asks: asks)
        }
        if !fits { prompt = MeetingSummary.outcomePrompt(drafts.map { SummaryDraft(text: $0.text) }) }
        var outcome = MeetingOutcome(text: "")
        do {
            outcome = try await SummaryService.asking(asks.outcome, prompt)
        } catch {
            try Task.checkCancellation()
            ParolaLog.notice(.ai, "the notes of the meeting's parts could not be joined, keeping them all", [.count: .int(drafts.count)])
        }
        if !fits { outcome.overtaken = [:] }
        guard !outcome.overtaken.isEmpty else { return MeetingSummary.joined(drafts, outcome: outcome, topics: topics) }
        return await asks.lookup.reading { [outcome] in MeetingSummary.joined(drafts, outcome: outcome, topics: topics.asking($0)) }
            ?? MeetingSummary.joined(drafts, outcome: outcome, topics: topics)
    }

    private func summariseText(_ transcript: Transcript, options: SummaryOptions) async throws -> Summary {
        try await summariseText(transcript, options: options) { [makeModel] instructions in
            if let makeModel { return try await makeModel(instructions) }
            return try await LanguageModelFactory.makeOnDevice(instructions: instructions)
        }
    }

    private func summariseText(
        _ transcript: Transcript,
        options: SummaryOptions,
        makeModel: @escaping @Sendable (String) async throws -> any LanguageModel
    ) async throws -> Summary {
        let options = SummaryService.namingLanguage(options, of: transcript).laidOut
        let heard = options.style == .meeting ? MeetingSummary.Heard(transcript, notesIn: options.outputLanguage) : nil
        let instructions = SummaryService.isBrief(transcript)
            ? SummaryService.briefInstructions(for: options)
            : SummaryService.textInstructions(for: options)
        let outcomeInstructions = MeetingSummary.outcomeTextInstructions + SummaryService.optionSentences(for: options)
            + SummaryService.headingReminder(for: options, headings: ["SUMMARY:", "OVERTAKEN:"])
        let model = try await makeModel(instructions)
        let lookup = WordLookup(language: options.outputLanguage, limit: lookupLimit, makeTagger: makeTagger)
        return try await summarise(transcript, options: options, asks: Asks(
            overhead: instructions,
            part: { await SummaryService.parse(try await SummaryService.reply(of: model, to: $0), heard: heard, lookup: lookup) },
            outcome: {
                let model = try await makeModel(outcomeInstructions)
                return MeetingSummary.parseOutcome(try await SummaryService.reply(of: model, to: $0))
            },
            lookup: lookup
        ))
    }

    /// A meeting's task can open with a name that only the system knows for one.
    private static func parse(_ raw: String, heard: MeetingSummary.Heard?, lookup: WordLookup) async -> SummaryDraft {
        guard let heard else { return parse(raw) }
        return await lookup.reading { parse(raw, heard: heard.asking($0)) } ?? parse(raw, heard: heard)
    }

    private static func reply(of model: any LanguageModel, to prompt: String) async throws -> String {
        do {
            return try await model.respond(to: prompt)
        } catch {
            ParolaLog.error(.ai, "summary model failed", [.error: .error(error)])
            throw FailureReason.modelError(error)
        }
    }

    #if canImport(FoundationModels)
    /// Tokens an answer may take, about twice a full one: without a limit, one that loses its way keeps every app's requests waiting for minutes.
    private static let longestAnswer = 2_500

    /// Whether an answer broke off before its form was filled in.
    @available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
    static func isUnfinished(_ error: any Error) -> Bool {
        if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *), error is GeneratedContent.ParsingError { return true }
        if let failure = error as? LanguageModelSession.GenerationError, case .decodingFailure = failure { return true }
        return false
    }

    @available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
    private func summariseStructured(_ transcript: Transcript, options: SummaryOptions) async throws -> Summary {
        try LanguageModelFactory.requireOnDevice()
        let brief = SummaryService.isBrief(transcript)
        let meeting = options.style == .meeting
        let options = SummaryService.namingLanguage(options, of: transcript).laidOut
        let heard = meeting ? MeetingSummary.Heard(transcript, notesIn: options.outputLanguage) : nil
        let inWords = brief ? SummaryService.briefInstructions(for: options) : SummaryService.textInstructions(for: options)
        let instructions = SummaryService.structuredInstructions(for: options, brief: brief)
        let outcomeInstructions = MeetingSummary.outcomeStructuredInstructions + SummaryService.optionSentences(for: options)
        let form = brief ? GenerableBriefSummary.generationSchema
            : meeting ? GenerableMeetingSummary.generationSchema : GenerableSummary.generationSchema
        let lookup = WordLookup(language: options.outputLanguage, limit: lookupLimit, makeTagger: makeTagger)
        let limit = GenerationOptions(maximumResponseTokens: SummaryService.longestAnswer)
        return try await summarise(transcript, options: options, asks: Asks(
            overhead: instructions + SummaryService.written(form),
            part: { prompt in
                let session = LanguageModelSession(instructions: instructions)
                do {
                    if brief { return try await session.respond(to: prompt, generating: GenerableBriefSummary.self, options: limit).content.draft }
                    guard let heard else { return try await session.respond(to: prompt, generating: GenerableSummary.self, options: limit).content.draft }
                    return try await session.respond(to: prompt, generating: GenerableMeetingSummary.self, options: limit).content.draft(heard: heard)
                } catch where LanguageModelFactory.isDeclined(error) || SummaryService.isUnfinished(error) {
                    ParolaLog.error(.ai, "on-device summary model failed", [.error: .error(error)])
                    // It minds filling in a form more than writing: the same part asked for as plain text is often answered.
                    let plain = try? await LanguageModelSession(instructions: inWords).respond(to: prompt, options: limit).content
                    try Task.checkCancellation()
                    guard let plain, !CardMetadata.looksLikeRefusal(plain) else { throw FailureReason.modelError(error) }
                    return await SummaryService.parse(plain, heard: heard, lookup: lookup)
                } catch {
                    ParolaLog.error(.ai, "on-device summary model failed", [.error: .error(error)])
                    throw FailureReason.modelError(error)
                }
            },
            outcome: { prompt in
                do {
                    return try await LanguageModelSession(instructions: outcomeInstructions)
                        .respond(to: prompt, generating: GenerableMeetingOutcome.self, options: limit).content.outcome
                } catch {
                    ParolaLog.error(.ai, "on-device summary model failed", [.error: .error(error)])
                    throw FailureReason.modelError(error)
                }
            },
            lookup: lookup
        ))
    }

    /// The form as the model is sent it, for sizing: it takes its share of the window.
    @available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
    static func written(_ form: GenerationSchema) -> String {
        (try? JSONEncoder().encode(form)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
    #endif

    /// About twenty seconds of speech: a greeting, a sound check or one remark. It gets one sentence and no chapters.
    static let briefTextBytes = 300

    static func isBrief(_ transcript: Transcript) -> Bool {
        var bytes = 0
        for segment in transcript.segments {
            bytes += segment.text.utf8.count
            if bytes > briefTextBytes { return false }
        }
        return true
    }

    /// The tasks of a short recording, less the ones with no word of it in them. Only notes in its own language can be compared with it.
    private static func withoutInventions(_ draft: SummaryDraft, from transcript: Transcript) -> [String] {
        let written = TextLanguageGuess.dominantLanguage(of: ([draft.text] + draft.actionItems).joined(separator: " "))
        guard let written, written == TextLanguageGuess.dominantLanguage(of: transcript.segments) else { return draft.actionItems }
        let heard = MeetingSummary.Heard(transcript, notesIn: written)
        return draft.actionItems.filter { !heard.saysNothing(of: $0) }
    }

    static func briefInstructions(for options: SummaryOptions) -> String {
        var out = """
        You summarise a very short recording. Respond with one factual sentence on what is said in it, in this form:

        SUMMARY:
        The sentence.
        """
        if options.actionItems {
            out += """


            Only when somebody in it says that something has to be done, add:

            ACTION ITEMS:
            One action per line starting with '- '.

            A greeting or a sound check has no action items.
            """
        }
        return out + optionSentences(for: options.withoutLayout) + headingReminder(for: options, headings: options.actionItems ? ["SUMMARY:", "ACTION ITEMS:"] : ["SUMMARY:"])
    }

    static func line(for segment: TranscriptSegment, options: SummaryOptions) -> String? {
        let body = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        let speakerPrefix: String
        if options.includeSpeakers,
           let speaker = segment.speaker?.trimmingCharacters(in: .whitespacesAndNewlines),
           !speaker.isEmpty {
            speakerPrefix = "\(speaker): "
        } else {
            speakerPrefix = ""
        }
        guard options.includeTimestamps else {
            return "\(speakerPrefix)\(body)\n"
        }
        return "\(Timecode.format(segment.start))  \(speakerPrefix)\(body)\n"
    }

    static func textInstructions(for options: SummaryOptions) -> String {
        if options.style == .meeting {
            let headings = ["SUMMARY:", "DECISIONS:", "OPEN POINTS:"] + (options.actionItems ? ["ACTION ITEMS:"] : []) + ["CHAPTERS:"]
            return MeetingSummary.textInstructions(for: options) + optionSentences(for: options) + headingReminder(for: options, headings: headings)
        }
        var out = textInstructionsBase
        if options.actionItems {
            out += "\n\nACTION ITEMS:\nOne action per line starting with '- '."
        }
        out += optionSentences(for: options)
        return out + headingReminder(for: options, headings: ["SUMMARY:", "CHAPTERS:"] + (options.actionItems ? ["ACTION ITEMS:"] : []))
    }

    /// Told the language alone, a small model translates the headings too, and the parser then finds no chapters.
    private static func headingReminder(for options: SummaryOptions, headings: [String]) -> String {
        guard options.outputLanguage != nil else { return "" }
        guard headings.count > 1, let last = headings.last else { return " Keep the heading \(headings.joined()) in English, exactly as written above." }
        return " Keep the headings \(headings.dropLast().joined(separator: ", ")) and \(last) in English, exactly as written above."
    }

    static func structuredInstructions(for options: SummaryOptions, brief: Bool = false) -> String {
        if brief {
            return "You summarise a very short recording. Produce one factual sentence on what is said in it. A greeting or a sound check has no action items."
                + optionSentences(for: options.withoutLayout)
        }
        if options.style == .meeting {
            return MeetingSummary.structuredInstructions(for: options) + optionSentences(for: options)
        }
        var out = structuredInstructionsBase
        if !options.actionItems {
            out += "\n\nLeave actionItems empty."
        }
        out += optionSentences(for: options)
        return out
    }

    private static func optionSentences(for options: SummaryOptions) -> String {
        var sentences: [String] = []
        if options.sections {
            sentences.append("Organise the summary under two to four short section headings.")
        }
        if options.bulletPoints {
            sentences.append("Write the summary as bullet points.")
        }
        if options.keyPointsOnly {
            sentences.append("Give only the key points, no narrative.")
        }
        if let code = options.outputLanguage {
            sentences.append("Write everything in \(TranscriptLanguageName.english(code)).")
        }
        if let customPrompt = options.customPrompt, !customPrompt.isEmpty {
            sentences.append("Additional instructions: \(customPrompt)")
        }
        guard !sentences.isEmpty else { return "" }
        return "\n\n" + sentences.joined(separator: " ")
    }

    private static let textInstructionsBase = """
    You summarise transcripts. Always respond with exactly two sections:

    SUMMARY:
    A two-to-four-sentence paragraph in plain prose. No bullet points, no headings inside the paragraph.

    CHAPTERS:
    One line per chapter, in the form "MM:SS  Short title". Three to six words for the title. Five to ten chapters total, fewer if the transcript is short.
    """

    private static let structuredInstructionsBase = """
    You summarise transcripts. Produce a two-to-four-sentence summary plus five to ten chapter markers. Each chapter has a start time copied from the timestamps in the transcript (MM:SS, or H:MM:SS past an hour) and a three-to-six-word title.
    """

    static let promptHeader = "Transcript follows. Each line is prefixed with its timestamp.\n\n"

    static func buildPrompt(for transcript: Transcript, options: SummaryOptions = .default, part: TranscriptWindows.Part? = nil) -> String {
        let note = part.map { "This is part \($0.index) of \($0.count) of a longer transcript. Mark \($0.chapters) chapter\($0.chapters == 1 ? "" : "s") for this part only.\n" } ?? ""
        return note + promptHeader + transcript.segments.compactMap { line(for: $0, options: options) }.joined()
    }

    static func windows(
        for transcript: Transcript,
        budget: TokenBudget,
        instructions: String,
        options: SummaryOptions = .default
    ) async -> [TranscriptWindows.Window] {
        await TranscriptWindows.split(
            transcript,
            budget: budget,
            instructions: instructions,
            line: { line(for: $0, options: options) },
            render: { buildPrompt(for: $0, options: options, part: .widest) }
        )
    }

    static func buildReducePrompt(_ partSummaries: [String]) -> String {
        var out = "These are summaries of consecutive parts of one longer transcript, in order. Combine them into a single summary of the whole transcript, in the same response format.\n"
        for (index, part) in partSummaries.enumerated() {
            out += "\nPart \(index + 1):\n\(part)\n"
        }
        return out
    }

    static func mergeChapters(_ chapters: [Chapter], echoWindowSeconds: Double = 600) -> [Chapter] {
        var out: [Chapter] = []
        for chapter in chapters.sorted(by: { $0.start < $1.start }) {
            if let last = out.last,
               last.title.compare(chapter.title, options: .caseInsensitive) == .orderedSame,
               chapter.start - last.start <= echoWindowSeconds {
                continue
            }
            out.append(chapter)
        }
        return out
    }

    /// Drops the chapter whose neighbours sit closest until `limit` are left, so the rest split the timeline evenly.
    static func thinChapters(_ chapters: [Chapter], to limit: Int = TranscriptWindows.chapterLimit, end: Double) -> [Chapter] {
        var kept = chapters.sorted { $0.start < $1.start }
        while kept.count > max(1, limit) {
            var drop = 1
            var narrowest = Double.infinity
            for index in 1..<kept.count {
                let after = index + 1 < kept.count ? kept[index + 1].start : max(end, kept[index].start)
                let span = after - kept[index - 1].start
                if span < narrowest {
                    narrowest = span
                    drop = index
                }
            }
            kept.remove(at: drop)
        }
        return kept
    }

    static func mergeActionItems(_ items: [String]) -> [String] {
        var out: [String] = []
        var seen: Set<String> = []
        for raw in items {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let words = trimmed.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }
            let key = words.isEmpty ? trimmed : words
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            out.append(trimmed)
        }
        return out
    }

    /// Reads a reply by its headings. `heard` is a meeting's transcript: its reply has two sections more, and owners and dates to check.
    static func parse(_ raw: String, heard: MeetingSummary.Heard? = nil) -> SummaryDraft {
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let headers = ["SUMMARY", "CHAPTERS", "ACTION ITEMS"] + (heard == nil ? [] : ["DECISIONS", "OPEN POINTS", "OPEN QUESTIONS"])
        var summaryParagraphs: [[String]] = []
        var currentParagraph: [String] = []
        var draft = SummaryDraft(text: "")
        var noteLines: [String: [String]] = [:]

        // A reply that never says SUMMARY: is all summary — small local models drop the header under
        // extra instructions. An explicit SUMMARY: section replaces whatever came before it.
        var section = "SUMMARY"
        var sawSummaryHeader = false
        // A section the model named in its own words ends at the first line that isn't one of its kind, which goes back to the summary.
        var endsAtOtherLines = false
        var afterItem = false
        var namedChapters = false

        func flushParagraph() {
            if !currentParagraph.isEmpty {
                summaryParagraphs.append(currentParagraph)
                currentParagraph = []
            }
        }

        for (index, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if let header = sectionHeader(line, among: headers) {
                section = header.name == "OPEN QUESTIONS" ? "OPEN POINTS" : header.name
                endsAtOtherLines = false
                if section == "SUMMARY" {
                    if !sawSummaryHeader {
                        sawSummaryHeader = true
                        summaryParagraphs.removeAll()
                        currentParagraph.removeAll()
                    }
                    if !header.remainder.isEmpty { currentParagraph.append(header.remainder) }
                } else {
                    flushParagraph()
                    if heard != nil, !header.remainder.isEmpty { noteLines[section, default: []].append(header.remainder) }
                }
                continue
            }
            if let name = TranslatedHeadings.section(at: index, of: lines, isMeeting: heard != nil, afterChapters: namedChapters) {
                flushParagraph()
                section = name
                endsAtOtherLines = true
                afterItem = false
                if name == "CHAPTERS" { namedChapters = true }
                continue
            }
            if endsAtOtherLines, section != "SUMMARY", !line.isEmpty {
                let isItem = section == "CHAPTERS" ? parseChapter(line) != nil : TranslatedHeadings.isListItem(line)
                let isHeading = SummaryMarkdown.strip(line[...]).kind == .heading || line.hasSuffix(":")
                if !isItem, section == "CHAPTERS" || !afterItem || isHeading { section = "SUMMARY" }
            }
            afterItem = !line.isEmpty

            if section == "SUMMARY" {
                if line.isEmpty {
                    flushParagraph()
                } else {
                    currentParagraph.append(rawLine)
                }
                continue
            }
            if section == "CHAPTERS" {
                if let chapter = SummaryService.parseChapter(line) { draft.chapters.append(chapter) }
                continue
            }
            if heard != nil {
                noteLines[section, default: []].append(line)
                continue
            }
            let item = line.drop(while: { "-•* ".contains($0) }).trimmingCharacters(in: .whitespaces)
            guard MeetingSummary.said(item) != nil else { continue }
            draft.actionItems.append(item)
        }
        flushParagraph()
        if let heard {
            draft.decisions = MeetingSummary.stated(MeetingSummary.notes(in: noteLines["DECISIONS"] ?? []), in: .decisions)
            draft.openPoints = MeetingSummary.stated(MeetingSummary.notes(in: noteLines["OPEN POINTS"] ?? []), in: .openPoints)
            draft.actionItems = MeetingSummary.notes(in: noteLines["ACTION ITEMS"] ?? [])
                .compactMap { MeetingSummary.actionItem(from: $0, heard: heard) }
        }
        draft.actionItems = MeetingSummary.stated(draft.actionItems, in: .actionItems)

        draft.text = summaryParagraphs
            .map(SummaryService.paragraph)
            .joined(separator: "\n\n")
            .trimmingCharacters(in: .whitespaces)
        return draft
    }

    /// Lines a model wrapped become one again; a heading, a list item, a quote and a table row stay on lines of their own.
    static func paragraph(_ lines: [String]) -> String {
        var out: [String] = []
        var goesOn = false
        for line in lines {
            var body = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if body.hasPrefix("• ") { body = "-" + body.dropFirst() }
            if body.prefixMatch(of: /#{1,6} |\|/) != nil {
                out.append(body)
                goesOn = false
            } else if body.prefixMatch(of: /[-*+] |[0-9]{1,3}[.)] |>/) != nil {
                out.append(line.prefix(while: \.isWhitespace) + body)
                goesOn = true
            } else if goesOn, let last = out.popLast() {
                out.append(last + " " + body)
            } else {
                out.append(body)
                goesOn = true
            }
        }
        return out.joined(separator: "\n")
    }

    /// The section a header line opens and the text after the header on that line. Models wrap the header in
    /// markdown ("**Summary**", "## CHAPTERS:") and small ones drop the colon, so a bare header line counts too.
    static func sectionHeader(_ line: String, among names: [String]) -> (name: String, remainder: String)? {
        let header = line.drop(while: { "#*_ ".contains($0) })
        let upper = header.uppercased()
        for name in names where upper.hasPrefix(name) {
            let rest = header.dropFirst(name.count)
            guard let next = rest.first else { return (name, "") }
            guard ":*_#".contains(next) else { continue }
            return (name, rest.trimmingCharacters(in: CharacterSet(charactersIn: " :*_#")))
        }
        return nil
    }

    static func parseChapter(_ line: String) -> Chapter? {
        guard !line.isEmpty else { return nil }
        let scanner = SmartChapters.stripLeadingMarkers(line)

        let parts = scanner.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count == 2 else { return nil }
        let timeToken = String(parts[0]).trimmingCharacters(in: CharacterSet(charactersIn: "*_[]()`"))
        guard let seconds = SummaryService.parseClock(timeToken) else { return nil }
        return Chapter.cleaned(title: String(parts[1]), start: seconds)
    }

    static func parseClock(_ s: String) -> Double? {
        Format.parseClockTimestamp(s)
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@Generable
struct GenerableSummary: Sendable {
    // The lists come first: asked for the text first, the model often starts on the chapters inside it and never finishes.
    @Guide(description: "Five to ten chapter markers covering the transcript in order.", .maximumCount(10))
    var chapters: [GenerableChapter]

    @Guide(description: "Concrete action items, one per entry; empty when none.", .maximumCount(12))
    var actionItems: [String]

    @Guide(description: "The summary itself, two to four sentences, laid out as the instructions ask.")
    var summary: String

    var draft: SummaryDraft {
        SummaryDraft(
            text: summary.trimmingCharacters(in: .whitespacesAndNewlines),
            chapters: chapters.compactMap(\.chapter),
            actionItems: actionItems.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        )
    }
}

@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@Generable
struct GenerableBriefSummary: Sendable {
    @Guide(description: "One factual sentence.")
    var summary: String

    /// Asked so that the model settles it before it fills the list. What it lists stays either way.
    @Guide(description: "True only when somebody says that a thing has to be done later.")
    var hasTasks: Bool

    @Guide(description: "What somebody says has to be done, one per entry; empty when none.", .maximumCount(5))
    var actionItems: [String]

    var draft: SummaryDraft {
        SummaryDraft(
            text: summary.trimmingCharacters(in: .whitespacesAndNewlines),
            actionItems: MeetingSummary.stated(actionItems.compactMap(MeetingSummary.said), in: .actionItems)
        )
    }
}

@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@Generable
struct GenerableChapter: Sendable {
    @Guide(description: "Where the chapter starts, as MM:SS or H:MM:SS like the transcript's timestamps.")
    var start: String

    @Guide(description: "Three to six words.")
    var title: String

    var chapter: Chapter? {
        SummaryService.parseClock(start).flatMap { Chapter.cleaned(title: title, start: $0) }
    }
}
#endif
