import Foundation

/// What the Mac's desktop widgets show: the newest transcript, today's totals and the take under way. The app writes it
/// into its App Group container; the widget extension only reads it.
public struct DesktopWidgetSnapshot: Codable, Equatable, Sendable {
    public struct Latest: Codable, Equatable, Sendable {
        public let id: String
        /// nil when titles are kept out of widgets.
        public let title: String?
        public let firstLine: String?
        public let date: Date
        public let durationSeconds: Double?

        public init(id: String, title: String?, firstLine: String?, date: Date, durationSeconds: Double?) {
            self.id = id
            self.title = title
            self.firstLine = firstLine
            self.date = date
            self.durationSeconds = durationSeconds
        }
    }

    public struct Today: Codable, Equatable, Sendable {
        /// nil when dictation is switched off for this Mac.
        public let wordsDictated: Int?
        public let minutesTranscribed: Int
        /// The midnight these numbers stop counting at.
        public let end: Date

        public init(wordsDictated: Int?, minutesTranscribed: Int, end: Date) {
            self.wordsDictated = wordsDictated
            self.minutesTranscribed = minutesTranscribed
            self.end = end
        }
    }

    public enum Take: Codable, Equatable, Sendable {
        /// `clockStart` is the moment a clock started at zero would read the take's length now; its pauses are taken out.
        case running(clockStart: Date)
        case paused(elapsed: Double)
    }

    /// The title and first line the app shows for an entry, handed in for the one `latestEntry(in:)` picks.
    public struct LatestText: Equatable, Sendable {
        public let id: String
        public let title: String
        public let firstLine: String?

        public init(id: String, title: String, firstLine: String?) {
            self.id = id
            self.title = title
            self.firstLine = firstLine
        }
    }

    public static let fileName = "desktop-widgets.json"
    static let firstLineLimit = 160

    public var latest: Latest?
    public var today: Today
    public var take: Take?
    public var canRecord: Bool

    public init(latest: Latest?, today: Today, take: Take?, canRecord: Bool) {
        self.latest = latest
        self.today = today
        self.take = take
        self.canRecord = canRecord
    }

    /// The entry the widgets call the last transcript: the newest one in the library that isn't a dictation.
    public static func latestEntry(in entries: [LibraryEntry]) -> LibraryEntry? {
        entries
            .lazy
            .filter { $0.deletedAt == nil && $0.category != .dictation }
            .max { $0.createdAt < $1.createdAt }
    }

    /// With `showsTitles` off nothing of a transcript's text goes in, only its date and length; with `showsDictation` off
    /// no dictation figure does.
    public static func make(
        entries: [LibraryEntry],
        latestText: LatestText?,
        showsTitles: Bool,
        showsDictation: Bool,
        canRecord: Bool,
        take: Take?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> DesktopWidgetSnapshot {
        let latest = latestEntry(in: entries).map { entry in
            let text = showsTitles && latestText?.id == entry.id ? latestText : nil
            return Latest(
                id: entry.id,
                title: text?.title,
                firstLine: text?.firstLine.flatMap(firstLine(of:)),
                date: entry.createdAt,
                durationSeconds: entry.durationSeconds
            )
        }
        return DesktopWidgetSnapshot(
            latest: latest,
            today: today(of: entries, showsDictation: showsDictation, now: now, calendar: calendar),
            take: take,
            canRecord: canRecord
        )
    }

    /// Words dictated and minutes transcribed since midnight, counted as the Statistics page counts them.
    public static func today(of entries: [LibraryEntry], showsDictation: Bool, now: Date, calendar: Calendar) -> Today {
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? now
        let todays = entries.filter { $0.createdAt >= start && $0.createdAt < end }
        let words = showsDictation
            ? LibraryStatistics.Dictation.compute(entries: todays, span: .last30Days, now: now, calendar: calendar).words
            : nil
        let seconds = LibraryStatistics.compute(entries: todays, now: now, calendar: calendar)
            .dailyActivity.filter { $0.start >= start }.reduce(0) { $0 + $1.audioSeconds }
        return Today(wordsDictated: words, minutesTranscribed: Int((seconds / 60).rounded()), end: end)
    }

    /// The snapshot as it reads at `date`: once its day is over, today's figures start again from zero.
    public func resolved(at date: Date, calendar: Calendar = .current) -> DesktopWidgetSnapshot {
        guard date >= today.end else { return self }
        let start = calendar.startOfDay(for: date)
        var copy = self
        copy.today = Today(
            wordsDictated: today.wordsDictated.map { _ in 0 },
            minutesTranscribed: 0,
            end: calendar.date(byAdding: .day, value: 1, to: start) ?? date
        )
        return copy
    }

    static func firstLine(of text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        guard let line else { return nil }
        guard line.count > firstLineLimit else { return line }
        return String(line.prefix(firstLineLimit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// What a widget shows from one snapshot, and when it should ask for the next.
public enum DesktopWidgetTimeline {
    public struct Entry: Equatable, Sendable {
        public let date: Date
        /// nil when there is nothing to read: the widgets then only offer to open Parola.
        public let snapshot: DesktopWidgetSnapshot?

        public init(date: Date, snapshot: DesktopWidgetSnapshot?) {
            self.date = date
            self.snapshot = snapshot
        }
    }

    public struct Plan: Equatable, Sendable {
        public let entries: [Entry]
        /// nil: the next timeline comes when the app writes a new snapshot.
        public let reloadAt: Date?
    }

    /// How often a widget showing a take looks again, since an app that crashed reloads nothing.
    static let takeRecheck: TimeInterval = 300

    /// The snapshot now, then again at midnight with today's figures at zero, and a reload there for the day after.
    public static func plan(
        for snapshot: DesktopWidgetSnapshot?, now: Date, rechecksTake: Bool = false, calendar: Calendar = .current
    ) -> Plan {
        guard let snapshot else { return Plan(entries: [Entry(date: now, snapshot: nil)], reloadAt: nil) }
        let current = snapshot.resolved(at: now, calendar: calendar)
        let midnight = current.today.end
        return Plan(
            entries: [
                Entry(date: now, snapshot: current),
                Entry(date: midnight, snapshot: current.resolved(at: midnight, calendar: calendar)),
            ],
            reloadAt: rechecksTake && current.take != nil ? min(midnight, now.addingTimeInterval(takeRecheck)) : midnight
        )
    }
}

/// The links a widget opens; the app reads them in its URL handler.
public enum DesktopWidgetLink {
    private static let keyName = "key"

    /// Starts a microphone recording, or shows the one under way. With the container's key the app knows it for a widget's and asks nothing.
    public static func record(scheme: String, key: String? = nil) -> URL {
        link(scheme: scheme, host: "record", query: key.map { [URLQueryItem(name: keyName, value: $0)] } ?? [])
    }

    /// The key a link carries, or nil for one without.
    public static func key(in url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == keyName }?.value
    }

    public static func open(entry id: String, scheme: String) -> URL {
        link(scheme: scheme, host: "open", query: [URLQueryItem(name: "entry", value: id)])
    }

    /// Brings Parola forward and does nothing else.
    public static func app(scheme: String) -> URL {
        link(scheme: scheme, host: "open")
    }

    private static func link(scheme: String, host: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        if !query.isEmpty { components.queryItems = query }
        return components.url ?? URL(string: "about:blank")!
    }
}
