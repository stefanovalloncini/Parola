import Foundation

extension LibraryStatistics {
    /// The two spans the activity chart draws: thirty calendar days ending today, twelve calendar months ending this month.
    public enum Span: Sendable, CaseIterable {
        case last30Days
        case last12Months

        public func start(now: Date, calendar: Calendar) -> Date {
            switch self {
            case .last30Days:
                let today = calendar.startOfDay(for: now)
                return calendar.date(byAdding: .day, value: -29, to: today) ?? today
            case .last12Months:
                let thisMonth = calendar.dateInterval(of: .month, for: now)?.start ?? calendar.startOfDay(for: now)
                return calendar.date(byAdding: .month, value: -11, to: thisMonth) ?? thisMonth
            }
        }
    }

    /// What the dictations kept in the library add up to over a span: their words, the pace they were spoken at, and
    /// the apps they went to, most words first.
    public struct Dictation: Equatable, Sendable {
        public struct AppRow: Equatable, Sendable, Identifiable {
            public let bundleID: String
            public let name: String
            public let words: Int

            public init(bundleID: String, name: String, words: Int) {
                self.bundleID = bundleID
                self.name = name
                self.words = words
            }

            public var id: String { bundleID }
        }

        public static let maximumApps = 5
        /// Less dictation than this gives a pace too noisy to show.
        public static let minimumPaceSeconds: Double = 60

        public let dictations: Int
        public let words: Int
        public let wordsPerMinute: Int?
        public let apps: [AppRow]

        public static let none = Dictation(dictations: 0, words: 0, wordsPerMinute: nil, apps: [])

        public init(dictations: Int, words: Int, wordsPerMinute: Int?, apps: [AppRow]) {
            self.dictations = dictations
            self.words = words
            self.wordsPerMinute = wordsPerMinute
            self.apps = apps
        }

        public static func compute(
            entries: [LibraryEntry],
            span: Span,
            now: Date = Date(),
            calendar: Calendar = .current,
            appName: (String) -> String = fallbackName(for:)
        ) -> Dictation {
            let start = span.start(now: now, calendar: calendar)
            var dictations = 0
            var words = 0
            var pacedWords = 0
            var pacedSeconds = 0.0
            var wordsByApp: [String: Int] = [:]

            for entry in entries
            where entry.deletedAt == nil && entry.category == .dictation && entry.createdAt >= start && entry.createdAt <= now {
                dictations += 1
                let counted = max(0, entry.wordCount ?? 0)
                words += counted
                if let bundleID = entry.sourceAppBundleID, !bundleID.isEmpty {
                    wordsByApp[bundleID, default: 0] += counted
                }
                if entry.wordCount != nil, let seconds = entry.durationSeconds, seconds.isFinite, seconds > 0 {
                    pacedWords += counted
                    pacedSeconds += seconds
                }
            }

            let apps = wordsByApp
                .map { AppRow(bundleID: $0.key, name: appName($0.key), words: $0.value) }
                .sorted { lhs, rhs in
                    if lhs.words != rhs.words { return lhs.words > rhs.words }
                    let byName = lhs.name.localizedStandardCompare(rhs.name)
                    if byName != .orderedSame { return byName == .orderedAscending }
                    return lhs.bundleID < rhs.bundleID
                }
                .prefix(maximumApps)

            return Dictation(
                dictations: dictations,
                words: words,
                wordsPerMinute: pacedSeconds >= minimumPaceSeconds
                    ? Int((Double(pacedWords) / (pacedSeconds / 60)).rounded())
                    : nil,
                apps: Array(apps)
            )
        }

        /// The name an app goes by when it isn't installed: the identifier's last part with its first letter capitalised.
        public static func fallbackName(for bundleID: String) -> String {
            guard let last = bundleID.split(separator: ".", omittingEmptySubsequences: false).last, !last.isEmpty else {
                return bundleID
            }
            return last.prefix(1).uppercased() + last.dropFirst()
        }
    }
}
