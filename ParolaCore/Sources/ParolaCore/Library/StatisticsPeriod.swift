import Foundation

extension LibraryStatistics {
    /// The part of the library to add up: the calendar week, month or year that holds now, or all of it.
    public enum Period: Sendable, CaseIterable {
        case week
        case month
        case year
        case all

        /// From the period's first moment to the first moment after it; nil for the whole library.
        public func interval(now: Date, calendar: Calendar) -> DateInterval? {
            switch self {
            case .week: return calendar.dateInterval(of: .weekOfYear, for: now)
            case .month: return calendar.dateInterval(of: .month, for: now)
            case .year: return calendar.dateInterval(of: .year, for: now)
            case .all: return nil
            }
        }

        /// The entries saved in the period. Each counts whole at the moment it was saved, also when its recording began before.
        public func entries(in entries: [LibraryEntry], now: Date, calendar: Calendar) -> [LibraryEntry] {
            guard let interval = interval(now: now, calendar: calendar) else { return entries }
            return entries.filter { $0.createdAt >= interval.start && $0.createdAt < interval.end }
        }
    }

    /// A period's transcripts in calendar steps, zero-filled and in order.
    public struct Activity: Equatable, Sendable {
        public enum Step: Sendable {
            case day
            case month
            case year

            public var component: Calendar.Component {
                switch self {
                case .day: return .day
                case .month: return .month
                case .year: return .year
                }
            }
        }

        public let step: Step
        public let buckets: [ActivityBucket]

        public init(step: Step, buckets: [ActivityBucket]) {
            self.step = step
            self.buckets = buckets
        }

        /// A library older than this is drawn by year, which then always gives three bars or more.
        static let maximumMonths = 24
        static let minimumMonths = 12

        /// Days for a week or a month, months for a year, and months or years for the whole library.
        public static func compute(
            entries: [LibraryEntry],
            period: Period,
            now: Date = Date(),
            calendar: Calendar = .current
        ) -> Activity {
            let active = period.entries(in: entries, now: now, calendar: calendar).filter { $0.deletedAt == nil }
            let (step, interval) = frame(of: active.map(\.createdAt), period: period, now: now, calendar: calendar)
            let starts = starts(of: step.component, in: interval, calendar: calendar)
            var counts = [Int](repeating: 0, count: starts.count)
            var audio = [Double](repeating: 0, count: starts.count)
            for entry in active {
                guard let index = starts.lastIndex(where: { $0 <= entry.createdAt }) else { continue }
                counts[index] += 1
                audio[index] += entry.transcribedAudioSeconds
            }
            return Activity(step: step, buckets: starts.indices.map {
                ActivityBucket(start: starts[$0], entries: counts[$0], audioSeconds: audio[$0])
            })
        }

        private static func frame(
            of dates: [Date], period: Period, now: Date, calendar: Calendar
        ) -> (Step, DateInterval) {
            if let interval = period.interval(now: now, calendar: calendar) {
                return (period == .year ? .month : .day, interval)
            }
            let first = min(dates.min() ?? now, now)
            let last = max(dates.max() ?? now, now)
            let months = whole(.month, from: first, to: last, calendar: calendar)
            let count = calendar.dateComponents([.month], from: months.start, to: months.end).month ?? 0
            if count > maximumMonths {
                return (.year, whole(.year, from: first, to: last, calendar: calendar))
            }
            guard count < minimumMonths,
                  let start = calendar.date(byAdding: .month, value: -minimumMonths, to: months.end)
            else { return (.month, months) }
            return (.month, DateInterval(start: start, end: months.end))
        }

        /// The calendar months or years that hold both dates, edge to edge.
        private static func whole(_ unit: Calendar.Component, from first: Date, to last: Date, calendar: Calendar) -> DateInterval {
            let start = calendar.dateInterval(of: unit, for: first)?.start ?? first
            let end = calendar.dateInterval(of: unit, for: last)?.end ?? last
            return DateInterval(start: start, end: max(start, end))
        }

        private static func starts(of unit: Calendar.Component, in interval: DateInterval, calendar: Calendar) -> [Date] {
            var starts = [interval.start]
            var offset = 1
            while let next = calendar.date(byAdding: unit, value: offset, to: interval.start),
                  let start = calendar.dateInterval(of: unit, for: next)?.start, start < interval.end {
                if start > starts[starts.count - 1] { starts.append(start) }
                offset += 1
            }
            return starts
        }
    }
}
