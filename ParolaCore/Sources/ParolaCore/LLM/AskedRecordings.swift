import Foundation

/// Which recordings a library question means, told by its words alone in the app's five languages: "yesterday", "in November", "my last
/// meeting", "how many recordings". None of those words is in the recordings it asks for.
struct AskedRecordings: Equatable {
    /// When the recordings were made.
    var period: DateInterval?
    /// The words that named the period, for a question that turns out to mean something else by them.
    var periodWords: [String] = []
    /// How many of the newest it asks for: one for "my last recording", all that can be read for "my latest recordings".
    var newest: Int?
    var onlyMeetings = false
    var counts = false
    /// It leans on the question before: "And who does that?"
    var followsUp = false
    /// It asks what was settled, so a line that settles something says more than its words.
    var asksDecision = false
    /// The words left to look for in the recordings.
    var terms: [String] = []

    init(_ question: String, now: Date = Date(), calendar: Calendar = .current) {
        let words = StatedFacts.folded(question).split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var named: Range<Int>?
        for index in words.indices where period == nil {
            if let found = Self.period(in: words, at: index, now: now, calendar: calendar) { (period, named) = (found.interval, index..<index + found.count) }
        }
        if let named { periodWords = Array(words[named]) }
        for (index, word) in words.enumerated() where Self.newestWords.contains(word) && named?.contains(index) != true {
            guard let noun = words[(index + 1)...].prefix(3).first(where: { Self.recordings.contains($0) || Self.recording.contains($0) }) else { continue }
            newest = Self.recording.contains(noun) ? 1 : .max
            onlyMeetings = Self.meetings.contains(noun)
        }
        counts = Self.quantity.contains { quantity in words.indices.contains { words[$0...].starts(with: quantity) } }
            && words.contains(where: Self.recordings.contains)
        followsUp = words.first.map(Self.openings.contains) == true || words.contains(where: Self.pronouns.contains)
        asksDecision = words.contains(where: Self.settles)
        let spent = Set(periodWords)
        terms = LibraryPassages.terms(of: question).filter { term in
            let word = StatedFacts.folded(term)
            return !spent.contains(word) && !Self.recording.contains(word) && !Self.recordings.contains(word) && !Self.newestWords.contains(word)
                && !Self.general.contains(word)
        }
    }

    // MARK: - Words

    /// Whether a word is of a decision: "decided", "deciso", "beschlossen".
    static func settles(_ word: String) -> Bool { decisions.contains { word.hasPrefix($0) } }

    private static let decisions = ["decid", "decis", "agreed", "approv", "beschl", "entschied", "einig"]
    private static func set(_ words: String) -> Set<String> { Set(words.split(separator: " ").map(String.init)) }

    private static let recording = set("""
    recording memo note lecture meeting call interview registrazione memo nota lezione riunione chiamata intervista grabacion nota clase \
    reunion llamada entrevista enregistrement note cours appel entretien aufnahme notiz vorlesung besprechung anruf gesprach
    """)
    private static let recordings = set("""
    recordings memos notes lectures meetings calls interviews registrazioni appunti lezioni riunioni chiamate interviste grabaciones notas \
    clases reuniones llamadas entrevistas enregistrements notes reunions appels entretiens aufnahmen notizen vorlesungen besprechungen anrufe \
    gesprache
    """)
    private static let meetings = set("meeting meetings riunione riunioni reunion reuniones reunions besprechung besprechungen")
    private static let newestWords = set("""
    last latest newest recent ultimo ultima ultimi ultime recente recenti ultimos ultimas reciente recientes dernier derniere derniers \
    dernieres recents letzte letzten letzter letztes neueste neuesten neuestes
    """)
    private static let quantity = ["how many", "quante", "quanti", "cuantas", "cuantos", "combien", "wie viele", "wieviele"]
        .map { $0.split(separator: " ").map(String.init) }
    private static let openings = set("and but so then e ed ma quindi y pero entonces et mais donc alors und aber dann")
    private static let pronouns = set("""
    it that he she him her they them lui lei loro quello quella questo ella ellos eso esto elle ils cela ca lui er ihn ihm ihr
    """)
    /// Words of the asking, not of what was said.
    private static let general = set("""
    record recorded talk talked talking discuss discussed happen happened decide decided summary summarize summarise list make made many much \
    times mention mentioned registrato parlato discusso successo deciso decidere riassunto riassumi riassumere elenco elenca dimmi fammi quante \
    quanti volte grabe grabado hablamos hablado paso decidimos decidido resumen resume lista cuantas cuantos veces enregistre parle discute \
    decide resume resumer liste combien aufgenommen gesprochen besprochen passiert entschieden zusammenfassung fasse zusammen liste viele hat \
    haben wir war was gibt dell nell all dall sull un
    """)

    // MARK: - Periods

    private static let phrases: [(words: [String], unit: Calendar.Component, back: Int)] = [
        ("today|this morning|this afternoon|this evening|tonight|oggi|stamattina|stasera|hoy|esta manana|esta tarde|aujourd hui|ce matin|ce soir|heute", .day, 0),
        ("yesterday|last night|ieri|ieri sera|ayer|anoche|hier|gestern", .day, 1),
        ("the day before yesterday|day before yesterday|l altro ieri|altro ieri|anteayer|avant hier|vorgestern", .day, 2),
        ("this week|questa settimana|esta semana|cette semaine|diese woche|dieser woche", .weekOfYear, 0),
        ("last week|settimana scorsa|scorsa settimana|semana pasada|semaine derniere|letzte woche|letzter woche|vergangene woche", .weekOfYear, 1),
        ("this month|questo mese|este mes|ce mois ci|ce mois|diesen monat|diesem monat", .month, 0),
        ("last month|mese scorso|scorso mese|mes pasado|mois dernier|letzten monat|letztem monat", .month, 1),
    ].flatMap { list, unit, back in
        list.split(separator: "|").map { (words: $0.split(separator: " ").map(String.init), unit: unit, back: back) }
    }.sorted { $0.words.count > $1.words.count }

    private static let units: [String: Calendar.Component] = [
        "day": .day, "days": .day, "giorno": .day, "giorni": .day, "dia": .day, "dias": .day, "jour": .day, "jours": .day, "tag": .day, "tagen": .day,
        "week": .weekOfYear, "weeks": .weekOfYear, "settimana": .weekOfYear, "settimane": .weekOfYear, "semana": .weekOfYear, "semanas": .weekOfYear,
        "semaine": .weekOfYear, "semaines": .weekOfYear, "woche": .weekOfYear, "wochen": .weekOfYear,
        "month": .month, "months": .month, "mese": .month, "mesi": .month, "mes": .month, "meses": .month, "mois": .month, "monat": .month, "monaten": .month,
    ]
    private static let tongues = SpokenNumbers.Language.allCases.map { SpokenNumbers(language: $0) }
    private static let upcoming = set("next coming prossimo prossima proximo proxima prochain prochaine nachsten nachster kommenden until by entro bis")

    private static func period(in words: [String], at index: Int, now: Date, calendar: Calendar) -> (interval: DateInterval, count: Int)? {
        let rest = words[index...]
        func interval(_ unit: Calendar.Component, back: Int) -> DateInterval? {
            calendar.date(byAdding: unit, value: -back, to: now).flatMap { calendar.dateInterval(of: unit, for: $0) }
        }
        if let phrase = phrases.first(where: { rest.starts(with: $0.words) }) {
            return interval(phrase.unit, back: phrase.back).map { ($0, phrase.words.count) }
        }
        // "Two weeks ago", "due settimane fa", "hace dos semanas", "il y a deux semaines", "vor zwei Wochen".
        func amount(_ at: Int) -> Int? { words.indices.contains(at) ? Int(words[at]) ?? tongues.lazy.compactMap { $0.word(words[at]) }.first.map { Int($0.value) } : nil }
        func unit(_ at: Int) -> Calendar.Component? { words.indices.contains(at) ? units[words[at]] : nil }
        if let count = amount(index), let named = unit(index + 1), words.indices.contains(index + 2), ["ago", "fa"].contains(words[index + 2]) {
            return interval(named, back: count).map { ($0, 3) }
        }
        for lead in [["hace"], ["il", "y", "a"], ["vor"]] where rest.starts(with: lead) {
            if let count = amount(index + lead.count), let named = unit(index + lead.count + 1) {
                return interval(named, back: count).map { ($0, lead.count + 2) }
            }
        }
        if index > 0, upcoming.contains(words[index - 1]) || rest.dropFirst().first.map(upcoming.contains) == true { return nil }
        let isLater = rest.dropFirst().first.map(["prossimo", "proximo", "prochain"].contains) == true
        if !isLater, let weekday = tongues.lazy.compactMap({ $0.weekday(words[index]) }).first {
            for back in 0...7 {
                guard let day = calendar.date(byAdding: .day, value: -back, to: now), (calendar.component(.weekday, from: day) + 5) % 7 + 1 == weekday else { continue }
                if back == 0, index > 0, newestWords.contains(words[index - 1]) { continue }
                return calendar.dateInterval(of: .day, for: day).map { ($0, 1) }
            }
        }
        return month(in: words, at: index, now: now, calendar: calendar)
    }

    /// "In November", "16 November", "November 16th", "il 9 dicembre": the last one there was.
    private static func month(in words: [String], at index: Int, now: Date, calendar: Calendar) -> (interval: DateInterval, count: Int)? {
        func day(_ at: Int) -> Int? {
            guard words.indices.contains(at), let value = Int(words[at].prefix { $0.isNumber }), (1...31).contains(value) else { return nil }
            return value
        }
        func named(_ at: Int) -> Int? { words.indices.contains(at) ? tongues.lazy.compactMap { $0.month(words[at]) }.first : nil }
        var parts = DateComponents(), count = 1
        if let first = day(index) {
            let link = words.indices.contains(index + 1) && ["of", "de"].contains(words[index + 1]) ? 1 : 0
            guard let month = named(index + 1 + link) else { return nil }
            (parts.day, parts.month, count) = (first, month, 2 + link)
        } else if let month = named(index) {
            parts.month = month
            if let after = day(index + 1) { (parts.day, count) = (after, 2) }
            // "May" and "march" are words of their own.
            let isAnnounced = index > 0 && ["in", "last", "of", "a", "nel", "di", "en", "de", "im", "letzten", "scorso"].contains(words[index - 1])
            if parts.day == nil, ["may", "march", "mars"].contains(words[index]), !isAnnounced { return nil }
        } else {
            return nil
        }
        let year = calendar.component(.year, from: now)
        for year in [year, year - 1] {
            parts.year = year
            guard let date = calendar.date(from: parts), date <= now else { continue }
            return calendar.dateInterval(of: parts.day == nil ? .month : .day, for: date).map { ($0, count) }
        }
        return nil
    }
}
