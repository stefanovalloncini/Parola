import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

/// One reply of a model, before the parts of a summary are put together. `decisions` and `openPoints` are a meeting's.
struct SummaryDraft: Equatable, Sendable {
    var text: String
    var decisions: [String] = []
    var openPoints: [String] = []
    var chapters: [Chapter] = []
    var actionItems: [String] = []
}

/// What a model says of a meeting's notes read together: what it was about, and which notes a later one overtakes, by their numbers.
struct MeetingOutcome: Equatable, Sendable {
    var text: String
    var overtaken: [Int: Int] = [:]
}

/// The Meeting style: what it asks for, how the parts of a long meeting come together, and how its sections are written.
enum MeetingSummary {
    // MARK: - Instructions

    private static let rules = """
    A decision is something the people in the meeting agreed on. If they change their mind later, note only what they end with. \
    An open point is something they still have to decide or find out after the meeting. What they settle or answer later in the meeting is not open. \
    An action item is a task somebody said they would do or accepted. Its owner is the person who will do it, not the person who asks. \
    When they only say that someone should do it and nobody answers, it has no owner. Never guess an owner or a date. \
    Small talk, a greeting or a sound check has no decisions, no open points and no action items.
    """

    static func textInstructions(for options: SummaryOptions) -> String {
        var out = """
        You write the notes of a meeting from its transcript. Each line has its time, then who speaks. Respond with these sections:

        SUMMARY:
        Two or three sentences in plain prose on what the meeting was about.

        DECISIONS:
        One per line starting with '- '.

        OPEN POINTS:
        One per line starting with '- '.
        """
        if options.actionItems {
            out += """


            ACTION ITEMS:
            One per line, in the form "- Name: task (day or time)". Write "- Task" without a name when nobody took it, and no brackets when no day was said.
            """
        }
        out += """


        CHAPTERS:
        One line per chapter, in the form "MM:SS  Short title". Three to six words for the title. Five to ten chapters total, fewer if the transcript is short.

        \(rules) Leave a section out, heading and all, when there is nothing for it.
        """
        return out
    }

    static func structuredInstructions(for options: SummaryOptions) -> String {
        """
        You write the notes of a meeting from its transcript. Each line has its time, then who speaks. \
        Produce a summary, the decisions, the open points, the action items, and five to ten chapter markers. Each chapter has a start time copied from the timestamps in the transcript (MM:SS, or H:MM:SS past an hour) and a three-to-six-word title.

        \(rules) Leave a list empty when there is nothing for it.
        """ + (options.actionItems ? "" : " Leave actionItems empty.")
    }

    // MARK: - Parts of a long meeting

    static let outcomeStructuredInstructions = """
    You are given the notes of one meeting, taken in consecutive parts and numbered. Say in two or three sentences what the whole meeting was about. \
    Then pair each note that no longer holds with the later note that takes its place: the later one decides otherwise, settles it or says the same thing. \
    A task that belongs to a decision they gave up no longer holds either. Most notes still hold and are not named.
    """

    static let outcomeTextInstructions = """
    \(outcomeStructuredInstructions) Respond with two sections:

    SUMMARY:
    The two or three sentences, in plain prose.

    OVERTAKEN:
    One pair per line, in the form "2 by 9": the note that no longer holds, then the later note that takes its place. Leave it empty when every note holds.
    """

    /// Every note of the parts with a number, in order, so a model can only drop one by naming it.
    static func outcomePrompt(_ parts: [SummaryDraft]) -> String {
        var out = "The notes follow, in the order of the meeting.\n"
        var number = 0
        for (index, part) in parts.enumerated() {
            out += "\nPart \(index + 1):\n\(part.text)\n"
            for (kind, notes) in [("Decision", part.decisions), ("Open point", part.openPoints), ("Action item", part.actionItems)] {
                for note in notes {
                    number += 1
                    out += "\(number). \(kind): \(note)\n"
                }
            }
        }
        return out
    }

    /// The parts' notes as they were taken, less the ones the outcome pairs with a note of a later part on the same thing.
    static func joined(_ parts: [SummaryDraft], outcome: MeetingOutcome) -> SummaryDraft {
        var notes: [(part: Int, stems: Set<Substring>)] = []
        for (index, part) in parts.enumerated() {
            for note in part.decisions + part.openPoints + part.actionItems { notes.append((index, stems(of: note))) }
        }
        let uses = Dictionary(notes.flatMap(\.stems).map { ($0, 1) }, uniquingKeysWith: +)

        // A small model pairs notes by counting up as readily as by reading them, so a pair counts only when both name one thing.
        func isOvertaken(_ number: Int) -> Bool {
            guard let later = outcome.overtaken[number], notes.indices.contains(later - 1) else { return false }
            let (note, by) = (notes[number - 1], notes[later - 1])
            return by.part > note.part && note.stems.intersection(by.stems).contains { uses[$0, default: 0] <= max(2, notes.count / 2) }
        }

        var number = 0
        func holding(_ notes: [String]) -> [String] {
            notes.filter { _ in
                number += 1
                return !isOvertaken(number)
            }
        }
        var out = SummaryDraft(text: outcome.text.isEmpty ? parts.map(\.text).joined(separator: "\n\n") : outcome.text)
        for part in parts {
            out.decisions += holding(part.decisions)
            out.openPoints += holding(part.openPoints)
            out.actionItems += holding(part.actionItems)
        }
        out.decisions = SummaryService.mergeActionItems(out.decisions)
        out.openPoints = SummaryService.mergeActionItems(out.openPoints)
        out.actionItems = SummaryService.mergeActionItems(out.actionItems)
        return out
    }

    /// The beginnings of a note's longer words, so "launch" and "launching" count as one, and the owner a task opens with.
    private static func stems(of note: String) -> Set<Substring> {
        let note = note.lowercased()
        var stems: Set<Substring> = Set(note.split { !$0.isLetter }.filter { $0.count > 4 }.map { $0.prefix(5) })
        if let owner = note.firstRange(of: ": ") { stems.insert(note[..<owner.lowerBound]) }
        return stems
    }

    static func parseOutcome(_ raw: String) -> MeetingOutcome {
        let lines = raw.components(separatedBy: .newlines)
        let header = lines.firstIndex { SummaryService.sectionHeader($0.trimmingCharacters(in: .whitespaces), among: ["OVERTAKEN"]) != nil }
        return MeetingOutcome(
            text: SummaryService.parse(lines[..<(header ?? lines.endIndex)].joined(separator: "\n")).text,
            overtaken: pairs(header.map { lines[$0...].compactMap { line in
                let numbers = line.split { !$0.isNumber }.compactMap { Int($0) }
                return numbers.count == 2 ? (numbers[0], numbers[1]) : nil
            } } ?? [])
        )
    }

    static func pairs(_ found: [(note: Int, later: Int)]) -> [Int: Int] {
        Dictionary(found.map { ($0.note, $0.later) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - Sections

    /// The notes in a section's lines, each on a line of its own without its list mark. With `marked`, a line without a mark runs on
    /// from the note above it, as a model wraps a long one; a section that uses no marks at all has one note a line.
    static func notes(in lines: [String], marked: Bool? = nil) -> [String] {
        let lines = lines.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let marked = marked ?? lines.contains { SummaryMarkdown.strip($0[...]).kind == .listItem }
        var notes: [String] = []
        var runsOn = false
        for line in lines {
            guard !line.isEmpty else {
                runsOn = false
                continue
            }
            let words = SummaryMarkdown.plainText(line[...])
            if runsOn, marked, SummaryMarkdown.strip(line[...]).kind == .plain {
                notes[notes.count - 1] += " " + words
            } else {
                notes.append(words)
            }
            runsOn = true
        }
        return notes.compactMap(said)
    }

    enum Section {
        case decisions, openPoints, actionItems

        /// What a line saying the section is empty calls it.
        var names: [String] {
            switch self {
            case .decisions: ["decision", "decisión", "décision", "decisã", "decisõ", "decided", "entscheid", "besluit"]
            case .openPoints: ["open point", "open question", "punti", "apert", "puntos", "points", "offene", "pontos", "punten"]
            case .actionItems: ["action", "task", "azion", "compit", "accion", "tarea", "tâche", "aufgabe", "taref", "actie"]
            }
        }
    }

    private static let emptyOpenings = [
        "no ", "nothing", "there are no", "there were no", "nessun", "non ci sono", "ningun", "ningún", "aucun", "il n'y a", "kein",
        "es gibt kein", "nenhum", "não há", "geen", "er zijn geen",
    ]

    /// A section whose one note says there are none, such as "No decisions were made", is empty.
    static func stated(_ notes: [String], in section: Section) -> [String] {
        guard notes.count == 1 else { return notes }
        let line = notes[0].lowercased().drop { !$0.isLetter }
        let saysNone = emptyOpenings.contains { line.hasPrefix($0) } && section.names.contains { line.contains($0) }
        return saysNone ? [] : notes
    }

    /// The page of a finished draft: what the meeting was about, then a heading and a list for what there is.
    static func text(of draft: SummaryDraft, language: String?) -> String {
        let headings = headings(in: language)
        var blocks = [draft.text]
        for (heading, notes) in [(headings.decisions, draft.decisions), (headings.openPoints, draft.openPoints)] where !notes.isEmpty {
            blocks.append("## \(heading)")
            blocks.append(notes.map { "- \($0)" }.joined(separator: "\n"))
        }
        return blocks.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The headings go with the text under them, not with the language the app runs in.
    private static func headings(in language: String?) -> (decisions: String, openPoints: String) {
        switch language {
        case "de": ("Entscheidungen", "Offene Punkte")
        case "es": ("Decisiones", "Puntos pendientes")
        case "fr": ("Décisions", "Points en suspens")
        case "it": ("Decisioni", "Punti aperti")
        case "nl": ("Besluiten", "Open punten")
        case "pt": ("Decisões", "Pontos em aberto")
        default: ("Decisions", "Open points")
        }
    }

    // MARK: - Owners and dates

    /// The words of a transcript and its speakers, to tell an owner or a date somebody said from one the model made up.
    struct Heard: Sendable {
        private let speakers: [String: String]
        private let words: Set<String>
        /// For the languages that don't put spaces between words.
        private let text: String
        /// What each speaker said that "someone" should do. Asking is not taking it on, and a model often reads it so.
        private let left: [(speaker: String, words: Set<String>)]
        /// Notes in another language than the transcript name things in words it doesn't have.
        private let sharesLanguage: Bool

        init(_ transcript: Transcript, notesIn language: String?) {
            var speakers: [String: String] = [:]
            var words: Set<String> = []
            var left: [(speaker: String, words: Set<String>)] = []
            for segment in transcript.segments {
                if let speaker = Format.presentationSpeakerLabel(segment.speaker), speakers[Self.folded(speaker)] == nil {
                    speakers[Self.folded(speaker)] = speaker
                    words.formUnion(Self.words(in: speaker))
                }
                words.formUnion(Self.words(in: segment.text))
                guard let speaker = Format.presentationSpeakerLabel(segment.speaker) else { continue }
                for sentence in segment.text.split(whereSeparator: { ".?!".contains($0) }) {
                    let said = Set(Self.words(in: String(sentence)))
                    if !said.isDisjoint(with: Self.anybody) { left.append((Self.folded(speaker), said)) }
                }
            }
            self.speakers = speakers
            self.words = words
            text = Self.folded(transcript.segments.map(\.text).joined(separator: " "))
            self.left = left
            sharesLanguage = language != nil && language == TextLanguageGuess.dominantLanguage(of: transcript.segments)
        }

        func owner(_ name: String?, of task: String) -> String? {
            guard let name = MeetingSummary.said(name) else { return nil }
            let taskWords = Self.words(in: task).filter { $0.count > 3 }
            if left.contains(where: { $0.speaker == Self.folded(name) && $0.words.intersection(taskWords).count > 1 }) { return nil }
            if let speaker = speakers[Self.folded(name)] { return speaker }
            return text.contains(Self.folded(name)) || Self.words(in: name).allSatisfy(words.contains) ? name : nil
        }

        func date(_ date: String?) -> String? {
            guard let date = MeetingSummary.said(date) else { return nil }
            guard sharesLanguage, !text.contains(Self.folded(date)) else { return date }
            return Self.words(in: date).contains { ($0.count > 3 || $0.contains(where: \.isNumber)) && words.contains($0) } ? date : nil
        }

        /// Whether a task is made of words the recording has: from a sound check a model makes "Confirm that the audio is clear".
        func speaks(of task: String) -> Bool {
            let named = Self.words(in: task).filter { $0.count > 3 }.map { $0.prefix(4) }
            guard sharesLanguage, task.contains(" "), !named.isEmpty else { return true }
            let said = Set(words.map { $0.prefix(4) })
            return named.filter(said.contains).count * 2 >= named.count
        }

        private static let anybody: Set<String> = [
            "someone", "somebody", "anyone", "anybody", "qualcuno", "qualcun", "alguien", "quelqu", "jemand", "alguem", "iemand",
        ]

        private static func folded(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }

        private static func words(in text: String) -> [String] {
            folded(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
    }

    /// "Anna: send the budget (Friday)", the form the summary's lists read a name from.
    static func actionItem(who: String?, what: String, byWhen: String?, heard: Heard) -> String? {
        guard let what = said(what.split(whereSeparator: \.isWhitespace).joined(separator: " ")) else { return nil }
        let task = what.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let owner = heard.owner(who, of: task).flatMap { task.lowercased().hasPrefix($0.lowercased() + " ") ? nil : "\($0): " } ?? ""
        let date = heard.date(byWhen).flatMap { task.localizedStandardContains($0) ? nil : " (\($0))" } ?? ""
        return owner + task + date
    }

    /// The same from a line a model wrote in that form, so a name or a date it made up comes off.
    static func actionItem(from line: String, heard: Heard) -> String? {
        var task = line[...]
        var date: Substring?
        if task.last == ")", let open = task.lastIndex(of: "(") {
            date = task[task.index(after: open)...].dropLast()
            task = task[..<open]
        }
        var owner: Substring?
        if let colon = task.firstIndex(of: ":"), task[task.index(after: colon)...].first?.isWhitespace == true,
           task[..<colon].split(separator: " ").count <= 3 {
            owner = task[..<colon]
            task = task[task.index(after: colon)...]
        }
        return actionItem(who: owner.map(String.init), what: String(task), byWhen: date.map(String.init), heard: heard)
    }

    /// Nil for an empty answer, or for a word that stands for one: a model writes "None" where it was told to leave a place empty.
    static func said(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let bare = text.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces)).lowercased()
        return bare.isEmpty || emptyAnswers.contains(bare) ? nil : text
    }

    private static let emptyAnswers: Set<String> = [
        "none", "nothing", "n/a", "null", "nil", "unknown", "unspecified", "not specified", "not mentioned", "unassigned",
        "nessuno", "nessuna", "niente", "non specificato", "non specificata", "ninguno", "ninguna", "nada", "no especificado",
        "aucun", "aucune", "rien", "non précisé", "keine", "keiner", "keines", "nichts", "nicht angegeben", "nenhum", "nenhuma", "geen",
        "name", "day or time",
    ]
}

#if canImport(FoundationModels)
@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@Generable
struct GenerableMeetingSummary: Sendable {
    @Guide(description: "Two or three sentences in plain prose on what the meeting was about.")
    var summary: String

    @Guide(description: "False for small talk, a greeting or a sound check, where nobody has anything to decide or to do.")
    var isAboutWork: Bool

    @Guide(description: "What the people in the meeting agreed on, one per entry; empty when nothing was decided.", .maximumCount(12))
    var decisions: [String]

    @Guide(description: "What they still have to decide or find out after the meeting, one per entry; empty when there is nothing.", .maximumCount(12))
    var openPoints: [String]

    @Guide(description: "What somebody said they would do or accepted, one per entry; empty when none.", .maximumCount(15))
    var actionItems: [GenerableMeetingTask]

    @Guide(description: "Five to ten chapter markers covering the transcript in order.", .maximumCount(10))
    var chapters: [GenerableChapter]

    func draft(heard: MeetingSummary.Heard) -> SummaryDraft {
        let decisions = MeetingSummary.stated(decisions.flatMap(Self.notes), in: .decisions)
        let isEmptyTalk = !isAboutWork && decisions.isEmpty
        return SummaryDraft(
            text: summary.trimmingCharacters(in: .whitespacesAndNewlines),
            decisions: decisions,
            openPoints: isEmptyTalk ? [] : MeetingSummary.stated(openPoints.flatMap(Self.notes), in: .openPoints),
            chapters: chapters.compactMap(\.chapter),
            actionItems: isEmptyTalk ? [] : actionItems.compactMap {
                MeetingSummary.actionItem(who: $0.owner, what: $0.task, byWhen: $0.byWhen, heard: heard)
            }
        )
    }

    /// One entry is one note, unless the model put a list in it.
    private static func notes(in entry: String) -> [String] {
        MeetingSummary.notes(in: entry.components(separatedBy: .newlines), marked: true)
    }
}

@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@Generable
struct GenerableMeetingTask: Sendable {
    @Guide(description: "What will be done, without the name or the date.")
    var task: String

    @Guide(description: "The name of the person who said they would do it, as the transcript writes it; nil when they only say that someone should do it.")
    var owner: String?

    @Guide(description: "The day or time it is due, in the words of the transcript; nil when nobody said one.")
    var byWhen: String?
}

@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@Generable
struct GenerableMeetingOutcome: Sendable {
    @Guide(description: "Two or three sentences in plain prose on what the whole meeting was about.")
    var summary: String

    @Guide(description: "The notes that no longer hold; usually empty.", .maximumCount(12))
    var overtaken: [GenerableOvertakenNote]

    var outcome: MeetingOutcome {
        MeetingOutcome(
            text: summary.trimmingCharacters(in: .whitespacesAndNewlines),
            overtaken: MeetingSummary.pairs(overtaken.map { ($0.note, $0.later) })
        )
    }
}

@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@Generable
struct GenerableOvertakenNote: Sendable {
    @Guide(description: "The number of the note that no longer holds.")
    var note: Int

    @Guide(description: "The number of the later note that takes its place.")
    var later: Int
}
#endif
