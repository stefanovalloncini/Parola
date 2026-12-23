import Foundation
import NaturalLanguage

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
    /// False when the model says that nobody in a meeting has anything to decide or to do.
    var isAboutWork = true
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
    Then pair each note that no longer holds with the later decision that takes its place: it decides otherwise, settles it or says the same thing. \
    Most notes still hold and are not named.
    """

    static let outcomeTextInstructions = """
    \(outcomeStructuredInstructions) Respond with two sections:

    SUMMARY:
    The two or three sentences, in plain prose.

    OVERTAKEN:
    One pair per line, in the form "2 by 9": the note that no longer holds, then the later decision that takes its place. Leave it empty when every note holds.
    """

    /// Every decision and open point of the parts with a number, in order, so a model can only drop one by naming it. The tasks
    /// stay whatever it says, so they aren't asked about.
    static func outcomePrompt(_ parts: [SummaryDraft]) -> String {
        var out = "The notes follow, in the order of the meeting.\n"
        var number = 0
        for (index, part) in parts.enumerated() {
            out += "\nPart \(index + 1):\n\(part.text)\n"
            for (kind, notes) in [("Decision", part.decisions), ("Open point", part.openPoints)] {
                for note in notes {
                    number += 1
                    out += "\(number). \(kind): \(note)\n"
                }
            }
        }
        return out
    }

    /// The parts' notes as they were taken, less the ones the outcome pairs with a later part's decision on the same thing.
    static func joined(_ parts: [SummaryDraft], outcome: MeetingOutcome, topics: Topics) -> SummaryDraft {
        var notes: [(part: Int, isDecision: Bool, topics: Set<String>)] = []
        for (index, part) in parts.enumerated() {
            notes += part.decisions.map { (index, true, topics.named(in: $0)) }
            notes += part.openPoints.map { (index, false, topics.named(in: $0)) }
        }
        let uses = Dictionary(notes.flatMap(\.topics).map { ($0, 1) }, uniquingKeysWith: +)

        // A small model pairs notes by counting up as readily as by reading them, so a pair counts only when both name one thing.
        func isOvertaken(_ number: Int) -> Bool {
            guard let later = outcome.overtaken[number], notes.indices.contains(later - 1) else { return false }
            let (note, by) = (notes[number - 1], notes[later - 1])
            return by.isDecision && by.part > note.part
                && note.topics.intersection(by.topics).contains { uses[$0, default: 0] <= max(2, notes.count / 2) }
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
        }
        out.decisions = SummaryService.mergeActionItems(out.decisions)
        out.openPoints = SummaryService.mergeActionItems(out.openPoints)
        out.actionItems = SummaryService.mergeActionItems(parts.flatMap(\.actionItems))
        return out
    }

    /// The things a note is about: its nouns, without people, days and the words any meeting uses. The system tags only the
    /// languages it has installed; in another a note has none, so nothing is dropped.
    struct Topics: Sendable {
        let language: String?
        private let people: Set<String>
        private let days: DayNames

        init(of parts: [SummaryDraft], speakers: [String], language: String?) {
            self.language = language
            let owners = parts.flatMap(\.actionItems).compactMap { item in item.firstRange(of: ": ").map { String(item[..<$0.lowerBound]) } }
            people = Set((speakers + owners).flatMap(Heard.words(in:)))
            days = DayNames(languages: [language, "en"].compactMap { $0 })
        }

        func named(in note: String) -> Set<String> {
            let note = note.replacing(/\s*\([^()]*\)\s*$/, with: "")
            let all = note.startIndex..<note.endIndex
            let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma, .nameType])
            tagger.string = note
            if let language { tagger.setLanguage(NLLanguage(language), range: all) }
            var named: Set<String> = []
            tagger.enumerateTags(in: all, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace, .omitPunctuation]) { tag, range in
                guard tag == .noun, tagger.tag(at: range.lowerBound, unit: .word, scheme: .nameType).0 != .personalName else { return true }
                let word = Heard.folded(tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue ?? String(note[range]))
                if !people.contains(word), !days.isName(word), !Self.common.contains(word) { named.insert(word) }
                return true
            }
            return named
        }

        private static let common: Set<String> = [
            "team", "group", "meeting", "decision", "company", "project", "date", "day", "week", "month", "year", "morning", "afternoon",
            "evening", "time", "end", "start", "today", "tomorrow", "gruppo", "riunione", "decisione", "azienda", "progetto", "data", "giorno",
            "settimana", "mese", "anno", "mattina", "pomeriggio", "sera", "fine", "inizio", "equipo", "grupo", "reunion", "empresa", "proyecto",
            "fecha", "dia", "semana", "mes", "ano", "manana", "tarde", "equipe", "groupe", "entreprise", "projet", "jour", "semaine", "mois",
            "annee", "matin", "soir", "gruppe", "besprechung", "entscheidung", "firma", "projekt", "datum", "tag", "woche", "monat", "jahr",
            "projeto", "manha", "via", "street", "vergadering", "groep", "bedrijf", "dag", "maand", "jaar",
        ]
    }

    static func parseOutcome(_ raw: String) -> MeetingOutcome {
        let lines = raw.components(separatedBy: .newlines)
        let header = lines.indices.first {
            SummaryService.sectionHeader(lines[$0].trimmingCharacters(in: .whitespaces), among: ["OVERTAKEN"]) != nil
                || TranslatedHeadings.section(at: $0, of: lines, isMeeting: true) == "OVERTAKEN"
        }
        return MeetingOutcome(
            text: SummaryService.parse(lines[..<(header ?? lines.endIndex)].joined(separator: "\n")).text,
            overtaken: pairs(header.map { lines[$0...].compactMap(pair) } ?? [])
        )
    }

    /// "2 by 9", however the model writes it: a line with two numbers.
    static func pair(_ line: String) -> (note: Int, later: Int)? {
        let numbers = line.split { !$0.isNumber }.compactMap { Int($0) }
        return numbers.count == 2 ? (numbers[0], numbers[1]) : nil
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
            case .decisions: ["decision", "decisión", "décision", "decisã", "decisõ", "decided", "agreed", "entscheid", "besluit"]
            case .openPoints: ["open point", "open question", "punti", "apert", "puntos", "points", "offene", "pontos", "punten"]
            case .actionItems: ["action", "task", "azion", "compit", "accion", "tarea", "tâche", "aufgabe", "taref", "actie"]
            }
        }
    }

    private static let emptyOpenings = [
        "no ", "nothing", "there are no", "there were no", "nessun", "non ci sono", "ningun", "ningún", "aucun", "il n'y a", "kein",
        "es gibt kein", "nenhum", "não há", "geen", "er zijn geen",
    ]

    /// A section whose one short note says there are none, such as "No decisions were made", is empty. "No decision on the price"
    /// is about something, so it stays.
    static func stated(_ notes: [String], in section: Section) -> [String] {
        guard notes.count == 1 else { return notes }
        let line = String(notes[0].lowercased().drop { !$0.isLetter })
        let words = line.split { !$0.isLetter }.map(String.init)
        let saysNone = words.count <= 7 && emptyOpenings.contains { line.hasPrefix($0) }
            && section.names.contains { line.contains($0) } && aboutWords.isDisjoint(with: words)
        return saysNone ? [] : notes
    }

    private static let aboutWords: Set<String> = [
        "on", "about", "for", "until", "before", "su", "sul", "sulla", "sulle", "sui", "per", "fino", "prima", "sobre", "para", "hasta",
        "sur", "pour", "avant", "über", "für", "zu", "zum", "zur", "bis", "over", "voor", "tot", "até", "with", "con", "avec", "mit", "met", "com",
    ]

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

    /// What a recording read in one part comes to. From small talk a small model makes up points and tasks, so they go when it
    /// says itself that the talk isn't about work and lists no decision.
    static func readWhole(_ draft: SummaryDraft) -> SummaryDraft {
        guard !draft.isAboutWork, draft.decisions.isEmpty else { return draft }
        var draft = draft
        draft.openPoints = []
        draft.actionItems = []
        return draft
    }

    // MARK: - Tasks

    /// "Anna: send the budget (Friday)", the form the summary's lists read a name from.
    static func actionItem(who: String?, what: String, byWhen: String?, heard: Heard) -> String? {
        guard let what = said(what.split(whereSeparator: \.isWhitespace).joined(separator: " ")) else { return nil }
        let task = what.hasSuffix(".") && !what.hasSuffix("..") ? String(what.dropLast()) : what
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
           task[..<colon].split(separator: " ").count <= 3, heard.isPerson(String(task[..<colon])) {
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

    /// The same for an owner or a date, where a model also writes "no date specified" or "nessun nome indicato".
    static func given(_ text: String?) -> String? {
        guard let text = said(text) else { return nil }
        let words = Heard.words(in: text)
        let saysNone = words.count <= 6 && !noWords.isDisjoint(with: words)
            && words.contains { word in givenStems.contains { word.contains($0) } }
        return saysNone ? nil : text
    }

    private static let noWords: Set<String> = [
        "no", "not", "none", "non", "nessun", "nessuno", "nessuna", "sin", "ningun", "ninguna", "pas", "aucun", "aucune", "nicht", "kein",
        "keine", "nao", "nenhum", "nenhuma", "niet", "geen",
    ]
    private static let givenStems = ["specif", "mention", "menzion", "mencion", "indicat", "indicad", "precis", "angegeb", "genannt", "genoemd"]

    private static let emptyAnswers: Set<String> = [
        "none", "nothing", "n/a", "null", "nil", "unknown", "unspecified", "not specified", "not mentioned", "unassigned",
        "nessuno", "nessuna", "niente", "non specificato", "non specificata", "ninguno", "ninguna", "nada", "no especificado",
        "aucun", "aucune", "rien", "non précisé", "keine", "keiner", "keines", "nichts", "nicht angegeben", "nenhum", "nenhuma", "geen",
        "name", "day or time", "no date", "nessuna data", "empty", "vuoto", "vacío", "vide", "leer", "vazio", "leeg",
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
        SummaryDraft(
            text: summary.trimmingCharacters(in: .whitespacesAndNewlines),
            decisions: MeetingSummary.stated(decisions.flatMap(Self.notes), in: .decisions),
            openPoints: MeetingSummary.stated(openPoints.flatMap(Self.notes), in: .openPoints),
            chapters: chapters.compactMap(\.chapter),
            actionItems: actionItems.compactMap {
                MeetingSummary.actionItem(who: $0.owner, what: $0.task, byWhen: $0.byWhen, heard: heard)
            },
            isAboutWork: isAboutWork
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

    @Guide(description: "The number of the later decision that takes its place.")
    var later: Int
}
#endif
