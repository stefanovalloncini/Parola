import Foundation

/// What an entry made from a CSV row keeps of it: the row's key, so the row never comes in twice, its date, notes and labels.
public struct ImportedEntry: Sendable, Equatable {
    /// The row's id, title and date together, as `MeetingRecord.importKey` makes it.
    public var key: String
    public var createdAt: Date
    /// Notes by segment id, as a manifest keeps them.
    public var segmentNotes: [String: String]
    public var labels: [String]

    public init(key: String, createdAt: Date, segmentNotes: [String: String] = [:], labels: [String] = []) {
        self.key = key
        self.createdAt = createdAt
        self.segmentNotes = segmentNotes
        self.labels = labels
    }
}

/// One meeting as a row of a library CSV.
public struct MeetingRecord: Sendable {
    public var id: String
    public var title: String
    public var createdAt: Date
    public var durationSeconds: Double?
    /// The library page the row belongs on; nil when the file doesn't say.
    public var kind: EntryCategory?
    public var summary: String?
    public var transcript: Transcript
    /// Notes by segment id, as a manifest keeps them.
    public var notes: [String: String]
    public var labels: [String]
    /// The lines written about the recording. Written to the notes column by their own times; a row read back has them as notes on its lines, or here when it has none.
    public var takeNotes: [TakeNote]
    /// The date as the file has it when it is only a day, so the row keeps its key in another time zone.
    var day: String?

    public init(
        id: String, title: String, createdAt: Date, durationSeconds: Double? = nil, kind: EntryCategory? = nil,
        summary: String? = nil, transcript: Transcript, notes: [String: String] = [:], labels: [String] = [],
        takeNotes: [TakeNote] = []
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.durationSeconds = durationSeconds
        self.kind = kind
        self.summary = summary
        self.transcript = transcript
        self.notes = notes
        self.labels = labels
        self.takeNotes = takeNotes
    }

    /// An entry imported from a CSV goes out under the id it came in with, so another library that took the same row skips it.
    /// Word timings stay behind: the file has no place for them.
    public init(_ loaded: LoadedEntry, title: String) {
        var transcript = loaded.document.transcript
        for index in transcript.segments.indices { transcript.segments[index].words = nil }
        self.init(
            id: loaded.entry.manifest.importKey.flatMap(MeetingCSV.rowID(fromKey:)) ?? loaded.entry.id,
            title: title,
            createdAt: loaded.entry.createdAt,
            durationSeconds: loaded.entry.durationSeconds ?? transcript.durationSeconds,
            kind: loaded.entry.category,
            summary: transcript.summary?.page(),
            transcript: transcript,
            notes: loaded.entry.segmentNotes,
            labels: loaded.entry.labels,
            takeNotes: loaded.entry.takeNotes
        )
    }

    /// The hidden copy of the row, and the mask that goes on numbering the people of the next one.
    public func hidingPersonalData(
        with finder: PersonalDataFinder, after earlier: PersonalDataMask?
    ) async -> (record: MeetingRecord, count: PersonalDataCount, mask: PersonalDataMask) {
        let content = PersonalDataContent(
            transcript: transcript, title: title, shortSummary: summary, labels: labels, takeNotes: takeNotes, segmentNotes: notes
        )
        let search = await finder.search(content, after: earlier)
        let mask = search.mask()
        let hidden = mask.hiding(content)
        var out = self
        if !MeetingCSV.isEntryID(id) { out.id = mask.hiding(name: id) }
        out.transcript = hidden.transcript
        out.title = hidden.title ?? ""
        out.summary = hidden.shortSummary
        out.labels = hidden.labels
        out.takeNotes = hidden.takeNotes
        out.notes = hidden.segmentNotes
        return (out, search.count(), mask)
    }

    /// Id, title and date together: two files that both number their rows 1, 2, 3 don't read as the same meetings.
    public var importKey: String {
        day.map { MeetingCSV.importKey(id: id, title: title, date: $0) } ?? momentKey
    }

    /// The key by the moment alone, which is what an export of the entry reads back with.
    var momentKey: String {
        MeetingCSV.importKey(id: id, title: title, date: MeetingCSV.wholeSeconds(createdAt))
    }

    public var imported: ImportedEntry {
        ImportedEntry(key: importKey, createdAt: createdAt, segmentNotes: notes, labels: labels)
    }
}

/// A library as one CSV file, `id,title,created,duration,kind,labels,summary,notes,transcript`, and back.
///
/// The transcript is one paragraph per turn: `[0:23] Name` on one line, the words on the next. Notes are `[0:23] note`
/// lines, and labels are one to a line. Turns that start in the same second carry milliseconds, `[0:23.400]`.
/// A field that starts with `=`, `+`, `-` or `@` gets an apostrophe before it, so no spreadsheet runs it as a formula; reading
/// takes it off. Reading also takes other apps' exports: fields split by commas, semicolons or tabs, whichever the header uses;
/// column names match ignoring case, spaces and underscores; `document_id`, `document_title` and `document_created`
/// stand for `id`, `title` and `created`; other columns are ignored.
public enum MeetingCSV {
    public static let columns = ["id", "title", "created", "duration", "kind", "labels", "summary", "notes", "transcript"]
    public static let importedModelName = "imported-csv"
    static let keySeparator = "\u{1F}"
    /// Longer than any recording: a bigger duration or timestamp is a different unit, read as none.
    static let longestSeconds: Double = 100 * 3600

    public enum Skip: Hashable, Sendable, CaseIterable {
        /// No id, title or created date.
        case missingField
        case badDate
        /// Before 1990 or more than a year ahead.
        case dateOutOfRange
        /// The library holds this row already, or the file had it on an earlier row.
        case duplicate
        case wrongFieldCount
    }

    public enum Refusal: Error, Equatable, Sendable {
        case notText
        case noHeader
        case missingColumns
        case unclosedQuote(line: Int)
    }

    /// The rows a library holds already: every entry's own id, and for each one it imported, the row it came from as it was then and as an export writes it now.
    public struct KnownRows: Sendable {
        public var entryIDs: Set<String>
        public var importKeys: Set<String>

        public init(entryIDs: Set<String> = [], importKeys: Set<String> = []) {
            self.entryIDs = entryIDs
            self.importKeys = importKeys
        }

        public func contains(_ record: MeetingRecord) -> Bool {
            entryIDs.contains(record.id) || importKeys.contains(record.importKey) || importKeys.contains(record.momentKey)
        }

        public mutating func insert(_ record: MeetingRecord) {
            importKeys.insert(record.importKey)
            if MeetingCSV.isEntryID(record.id) { entryIDs.insert(record.id) }
        }

        mutating func insert(_ entry: LibraryEntry) {
            entryIDs.insert(entry.id)
            guard let key = entry.manifest.importKey else { return }
            importKeys.insert(key)
            guard let row = MeetingCSV.rowID(fromKey: key) else { return }
            importKeys.insert(MeetingCSV.importKey(
                id: row, title: MeetingCSV.oneLine(entry.title), date: MeetingCSV.wholeSeconds(entry.createdAt)
            ))
            if MeetingCSV.isEntryID(row) { entryIDs.insert(row) }
        }
    }

    public struct Reading: Sendable {
        public var records: [MeetingRecord] = []
        public var skipped: [Skip: Int] = [:]

        public var skippedCount: Int { skipped.values.reduce(0, +) }

        mutating func skip(_ reason: Skip) {
            skipped[reason, default: 0] += 1
        }
    }

    static func importKey(id: String, title: String, date: String) -> String {
        [id, title, date].joined(separator: keySeparator)
    }

    /// Cut, not rounded, as a manifest and an export keep their dates.
    static func wholeSeconds(_ date: Date) -> String {
        String(Int(exactly: date.timeIntervalSince1970.rounded(.down)) ?? 0)
    }

    /// Whether a row's id is one a library made, a time and a UUID, which no other row can have.
    static func isEntryID(_ id: String) -> Bool {
        id.wholeMatch(of: /[0-9]{8}T[0-9]{6}-(.{36})/).flatMap { UUID(uuidString: String($0.1)) } != nil
    }

    static func rowID(fromKey key: String) -> String? {
        key.components(separatedBy: keySeparator).first.flatMap { $0.isEmpty ? nil : $0 }
    }

    // MARK: - Writing

    public static func write(_ records: [MeetingRecord]) -> String {
        var lines = [columns.joined(separator: ",")]
        for record in records {
            let fields = [
                record.id,
                record.title,
                record.createdAt.formatted(.iso8601),
                record.durationSeconds.map { String(Int(exactly: max(0, $0).rounded()) ?? 0) } ?? "",
                record.kind?.rawValue ?? "",
                record.labels.joined(separator: "\n"),
                record.summary ?? "",
                notesText(record.notes, takeNotes: record.takeNotes, segments: record.transcript.segments),
                turnsText(record.transcript.segments),
            ]
            lines.append(fields.map { CSVText.quoted(CSVText.asText($0)) }.joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    static func turnsText(_ segments: [TranscriptSegment]) -> String {
        let shared = sharedSeconds(segments)
        return segments.compactMap { segment -> String? in
            let words = oneLine(segment.text)
            guard !words.isEmpty else { return nil }
            let name = Format.presentationSpeakerLabel(segment.speaker).map { " \($0)" } ?? ""
            return "[\(clock(segment.start, shared: shared))]\(name)\n\(words)"
        }
        .joined(separator: "\n\n")
    }

    static func notesText(_ notes: [String: String], takeNotes: [TakeNote] = [], segments: [TranscriptSegment]) -> String {
        let shared = sharedSeconds(segments)
        let starts = Dictionary(segments.map { (String($0.id), $0.start) }, uniquingKeysWith: { first, _ in first })
        let onLines = notes.compactMap { key, note -> (start: Double, id: Int, line: String)? in
            let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let start = starts[key], !text.isEmpty else { return nil }
            return (start, Int(key) ?? 0, "[\(clock(start, shared: shared))] \(text)")
        }
        let written = takeNotes.tidied().enumerated().map { index, note in
            (start: note.time, id: index, line: "[\(clock(note.time, shared: shared))] \(note.text)")
        }
        return (onLines + written).sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        .map(\.line)
        .joined(separator: "\n")
    }

    /// Whole seconds, with milliseconds in a second that two turns start in, so a note there finds its own turn again.
    static func clock(_ seconds: Double, shared: Set<Int> = []) -> String {
        let total = wholeSecond(seconds)
        let hours = total / 3600, minutes = (total % 3600) / 60, rest = total % 60
        let clock = hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
        guard shared.contains(total) else { return clock }
        return clock + String(format: ".%03d", Int(min(999, ((max(0, seconds) - Double(total)) * 1000).rounded())))
    }

    private static func wholeSecond(_ seconds: Double) -> Int {
        Int(exactly: max(0, seconds).rounded(.towardZero)) ?? 0
    }

    private static func sharedSeconds(_ segments: [TranscriptSegment]) -> Set<Int> {
        let written = segments.filter { !oneLine($0.text).isEmpty }.map { (wholeSecond($0.start), 1) }
        return Set(Dictionary(written, uniquingKeysWith: +).filter { $0.value > 1 }.keys)
    }

    // MARK: - Reading

    /// The rows that become meetings and the ones skipped, with why. Dates before 1990 or more than a year after `now` are skipped.
    public static func read(_ data: Data, known: KnownRows = KnownRows(), now: Date = Date()) throws(Refusal) -> Reading {
        guard var text = String(data: data, encoding: .utf8), !text.contains("\0") else { throw .notText }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let parsed = CSVText.records(in: text, separator: CSVText.separator(in: text))
        if let line = parsed.unclosedQuoteLine { throw .unclosedQuote(line: line) }
        var rows = parsed.records.filter { $0.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
        guard !rows.isEmpty else { throw .noHeader }
        let header = rows.removeFirst().map(columnKey)
        var column: [String: Int] = [:]
        for (index, key) in header.enumerated() where column[key] == nil { column[key] = index }
        guard ["id", "title", "created"].allSatisfy({ column[$0] != nil }) else { throw .missingColumns }

        let dates = DateReader()
        let earliest = Date(timeIntervalSince1970: 631_152_000)
        let latest = now.addingTimeInterval(365 * 24 * 3600)
        var reading = Reading()
        var taken = known
        for row in rows {
            guard row.count == header.count else {
                reading.skip(.wrongFieldCount)
                continue
            }
            func value(_ name: String) -> String {
                column[name].map { CSVText.original(row[$0].trimmingCharacters(in: .whitespacesAndNewlines)) } ?? ""
            }
            let id = value("id"), title = oneLine(value("title")), created = value("created")
            guard !id.isEmpty, !title.isEmpty, !created.isEmpty else {
                reading.skip(.missingField)
                continue
            }
            guard let createdAt = dates.date(from: created) else {
                reading.skip(.badDate)
                continue
            }
            guard createdAt >= earliest, createdAt <= latest else {
                reading.skip(.dateOutOfRange)
                continue
            }
            let duration = seconds(from: value("duration"))
            let notesColumn = value("notes")
            var turns = segments(fromTurns: value("transcript"), duration: duration)
            var notes: [String: String] = [:]
            var takeNotes: [TakeNote] = []
            if turns.isEmpty, header == columns {
                takeNotes = stampedNotes(notesColumn).map { TakeNote(time: $0.start, text: $0.text) }
            } else if turns.isEmpty, !notesColumn.isEmpty {
                turns = segments(fromTurns: lines(of: notesColumn).joined(separator: " "), duration: duration, stamped: false)
            } else {
                notes = self.notes(fromLines: notesColumn, on: turns)
            }
            var transcript = Transcript(
                segments: turns, language: "unknown", modelName: importedModelName,
                durationSeconds: duration ?? turns.last?.end
            )
            let summary = value("summary")
            if !summary.isEmpty { transcript.summary = Summary(text: summary, provider: "") }
            var record = MeetingRecord(
                id: id, title: title, createdAt: createdAt, durationSeconds: duration,
                kind: EntryCategory(rawValue: value("kind").lowercased()).flatMap { $0 == .dictation ? nil : $0 },
                summary: summary.isEmpty ? nil : summary, transcript: transcript, notes: notes, labels: LibraryLabel.distinct(lines(of: value("labels"))),
                takeNotes: takeNotes
            )
            if created.count == 10, created.contains("-") { record.day = created }
            guard !taken.contains(record) else {
                reading.skip(.duplicate)
                continue
            }
            taken.insert(record)
            reading.records.append(record)
        }
        return reading
    }

    private static let columnAliases = ["documentid": "id", "documenttitle": "title", "documentcreated": "created"]

    static func columnKey(_ name: String) -> String {
        let key = name.lowercased().filter { !$0.isWhitespace && $0 != "_" }
        return columnAliases[key] ?? key
    }

    /// `[m:ss] Name` then the words, or `[m:ss] Name: words` on one line; text before the first stamp is an unnamed turn at 0:00.
    /// Unstamped text is one unnamed turn at 0:00 whatever it holds.
    static func segments(fromTurns text: String, duration: Double?, stamped: Bool = true) -> [TranscriptSegment] {
        var turns: [(start: Double, head: String, body: [String])] = []
        var before: [String] = []
        for line in lines(of: text) {
            if stamped, let stamp = stamp(line) {
                turns.append((stamp.seconds, stamp.rest, []))
            } else if turns.isEmpty {
                before.append(line)
            } else {
                turns[turns.count - 1].body.append(line)
            }
        }
        var spoken: [(start: Double, speaker: String?, text: String)] = []
        if !before.isEmpty { spoken.append((0, nil, before.joined(separator: " "))) }
        for turn in turns {
            let (speaker, words) = speakerAndWords(head: turn.head, body: turn.body)
            if !words.isEmpty { spoken.append((turn.start, speaker, words)) }
        }
        let ordered = spoken.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
        return ordered.enumerated().map { index, turn in
            let end: Double = if index + 1 < ordered.count {
                ordered[index + 1].start
            } else if let duration, duration > turn.start {
                duration
            } else {
                turn.start + max(1, Double(turn.text.split(separator: " ").count) * 0.4)
            }
            return TranscriptSegment(id: index, start: turn.start, end: end, text: turn.text, speaker: turn.speaker)
        }
    }

    private static func speakerAndWords(head: String, body: [String]) -> (String?, String) {
        let rest = body.joined(separator: " ")
        if let colon = head.range(of: ": ") ?? (head.hasSuffix(":") ? head.range(of: ":", options: .backwards) : nil) {
            let name = head[..<colon.lowerBound].trimmingCharacters(in: .whitespaces)
            guard readsAsName(name) else { return (nil, [head, rest].filter { !$0.isEmpty }.joined(separator: " ")) }
            let words = [head[colon.upperBound...].trimmingCharacters(in: .whitespaces), rest].filter { !$0.isEmpty }
            return (name.isEmpty ? nil : name, words.joined(separator: " "))
        }
        if !rest.isEmpty { return (head.isEmpty ? nil : head, rest) }
        return (nil, head)
    }

    /// A colon ends spoken words as well as names: up to four words, or six that end in a capital as "Maria José de la Cruz" does,
    /// and 40 characters with no end of a sentence, which leaves "Prof. Rossi" a name.
    static func readsAsName(_ text: String) -> Bool {
        let words = text.split(separator: " ")
        guard words.count <= 4 || (words.count <= 6 && words.last?.first?.isUppercase == true) else { return false }
        return text.count <= 40 && text.firstMatch(of: /[!?;…]|[^\s.]{5,}\.(\s|$)/) == nil
    }

    /// Each `[m:ss] note` goes on the last turn that starts by then.
    static func notes(fromLines text: String, on segments: [TranscriptSegment]) -> [String: String] {
        guard let first = segments.first else { return [:] }
        var byID: [String: String] = [:]
        for note in stampedNotes(text) {
            let key = String((segments.last { $0.start <= note.start } ?? first).id)
            byID[key] = byID[key].map { $0 + "\n" + note.text } ?? note.text
        }
        return byID
    }

    /// The notes column's `[m:ss] note` lines; one without a stamp carries on the note above it.
    private static func stampedNotes(_ text: String) -> [(start: Double, text: String)] {
        var notes: [(start: Double, lines: [String])] = []
        for line in lines(of: text) {
            if let stamp = stamp(line) {
                notes.append((stamp.seconds, [stamp.rest]))
            } else if notes.isEmpty {
                notes.append((0, [line]))
            } else {
                notes[notes.count - 1].lines.append(line)
            }
        }
        return notes.compactMap { note in
            let text = note.lines.filter { !$0.isEmpty }.joined(separator: "\n")
            return text.isEmpty ? nil : (note.start, text)
        }
    }

    private static func lines(of text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func stamp(_ line: String) -> (seconds: Double, rest: String)? {
        guard line.first == "[", let close = line.firstIndex(of: "]"),
              let seconds = clockSeconds(line[line.index(after: line.startIndex)..<close]) else { return nil }
        return (seconds, line[line.index(after: close)...].trimmingCharacters(in: .whitespaces))
    }

    /// `m:ss` or `h:mm:ss`, the seconds maybe with a fraction, up to `longestSeconds`.
    static func clockSeconds(_ text: Substring) -> Double? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        var total = 0.0
        for (index, part) in parts.enumerated() {
            let last = index == parts.count - 1
            guard !part.isEmpty, part.count <= 9, part.allSatisfy({ $0.isASCII && ($0.isNumber || (last && $0 == ".")) }),
                  let value = Double(part) else { return nil }
            total = total * 60 + value
        }
        return total <= longestSeconds ? total : nil
    }

    /// Plain seconds, or a clock, up to `longestSeconds`.
    static func seconds(from text: String) -> Double? {
        if let value = Double(text), value.isFinite, value >= 0 { return value <= longestSeconds ? value : nil }
        return clockSeconds(Substring(text))
    }

    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// `yyyy-MM-dd`, then maybe a `T` or a space, a time to the minute, the second or a fraction, and a zone; or epoch seconds or milliseconds.
    /// A bare date is at local midnight, and a time with no zone is local.
    struct DateReader {
        private let calendar = Calendar(identifier: .gregorian)

        func date(from text: String) -> Date? {
            if text.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }), let number = Double(text), number.isFinite {
                return Date(timeIntervalSince1970: number >= 100_000_000_000 ? number / 1000 : number)
            }
            let written = /([0-9]{4})-([0-9]{2})-([0-9]{2})(?:[T ]([0-9]{2}):([0-9]{2})(?::([0-9]{2})(\.[0-9]+)?)? ?(Z|UTC|[+\-][0-9]{2}(?::?[0-9]{2})?)?)?/
            guard let (_, year, month, day, hour, minute, second, fraction, zone) = text.wholeMatch(of: written)?.output else { return nil }
            func number(_ digits: Substring?) -> Int { digits.flatMap { Int($0) } ?? 0 }
            var parts = DateComponents(calendar: calendar, year: number(year), month: number(month), day: number(day))
            guard parts.isValidDate, number(hour) < 24, number(minute) < 60, number(second) <= 60,
                  let timeZone = timeZone(zone) else { return nil }
            parts.timeZone = timeZone
            parts.hour = number(hour)
            parts.minute = number(minute)
            parts.second = number(second)
            return parts.date?.addingTimeInterval(fraction.flatMap { Double($0) } ?? 0)
        }

        private func timeZone(_ zone: Substring?) -> TimeZone? {
            guard let zone else { return .current }
            let digits = zone.compactMap(\.wholeNumberValue)
            guard digits.count >= 2 else { return .gmt }
            let minutes = digits.count == 4 ? digits[2] * 10 + digits[3] : 0
            let seconds = ((digits[0] * 10 + digits[1]) * 60 + minutes) * 60
            return TimeZone(secondsFromGMT: zone.first == "-" ? -seconds : seconds)
        }
    }
}

/// RFC 4180: a separator between fields, CRLF or LF between records, and a quoted field may hold separators, doubled quotes and line breaks.
enum CSVText {
    /// A field already starting with an apostrophe and one of those signs gets one more, so `original` gives every field back.
    static func asText(_ field: String) -> String {
        let field = field.trimmingCharacters(in: .whitespacesAndNewlines)
        return field.prefixMatch(of: /'*[=+\-@]/) == nil ? field : "'" + field
    }

    static func original(_ field: String) -> String {
        field.prefixMatch(of: /'+[=+\-@]/) == nil ? field : String(field.dropFirst())
    }

    static func quoted(_ field: String) -> String {
        guard field.contains(where: { $0 == "," || $0 == ";" || $0 == "\t" || $0 == "\"" || $0.isNewline }) else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// The separator the first line uses most, outside quotes: a comma, a semicolon or a tab, a comma on a tie.
    static func separator(in text: String) -> Unicode.Scalar {
        var counts: [Unicode.Scalar: Int] = [",": 0, ";": 0, "\t": 0]
        var inQuotes = false
        var seenContent = false
        for scalar in text.unicodeScalars {
            if scalar == "\"" {
                inQuotes.toggle()
            } else if !inQuotes, scalar == "\n" || scalar == "\r" {
                if seenContent { break }
            } else if !inQuotes, counts[scalar] != nil {
                counts[scalar, default: 0] += 1
            }
            if scalar != "\n", scalar != "\r", scalar != " " { seenContent = true }
        }
        let candidates: [Unicode.Scalar] = [";", "\t"]
        return candidates.reduce(",") { best, candidate in (counts[candidate] ?? 0) > (counts[best] ?? 0) ? candidate : best }
    }

    /// The records, and the line a quote that never closes opened on.
    static func records(in text: String, separator: Unicode.Scalar = ",") -> (records: [[String]], unclosedQuoteLine: Int?) {
        var records: [[String]] = []
        var record: [String] = []
        var field = String.UnicodeScalarView()
        var inQuotes = false
        var started = false
        var line = 1
        var quoteLine = 1
        var scalars = text.unicodeScalars.makeIterator()
        var next = scalars.next()
        while let scalar = next {
            next = scalars.next()
            started = true
            if scalar == "\n" || (scalar == "\r" && next != "\n") { line += 1 }
            if inQuotes {
                if scalar != "\"" {
                    field.append(scalar)
                } else if next == "\"" {
                    field.append(scalar)
                    next = scalars.next()
                } else {
                    inQuotes = false
                }
                continue
            }
            switch scalar {
            case "\"" where field.isEmpty:
                inQuotes = true
                quoteLine = line
            case separator:
                record.append(String(field))
                field = String.UnicodeScalarView()
            case "\r", "\n":
                if scalar == "\r", next == "\n" {
                    next = scalars.next()
                    line += 1
                }
                record.append(String(field))
                records.append(record)
                field = String.UnicodeScalarView()
                record = []
                started = false
            default:
                field.append(scalar)
            }
        }
        if started {
            record.append(String(field))
            records.append(record)
        }
        return (records, inQuotes ? quoteLine : nil)
    }
}
