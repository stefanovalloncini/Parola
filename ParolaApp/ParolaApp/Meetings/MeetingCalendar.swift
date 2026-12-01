import EventKit
import Foundation

/// Whether Parola may read event titles from the calendar.
enum MeetingCalendarAccess: Equatable, Sendable {
    case granted
    case notDetermined
    case refused
}

/// An event as a meeting's title needs it: nothing else is kept from the calendar.
struct MeetingCalendarEvent: Equatable, Sendable {
    var title: String?
    var start: Date
    var end: Date
    var isAllDay = false
    var declined = false
    var isCancelled = false
}

/// The calendar a meeting take reads its title from: one lookup when the take starts, never in the background.
protocol MeetingCalendar: Sendable {
    func access() -> MeetingCalendarAccess
    func requestAccess() async -> Bool
    func events(around start: Date) async -> [MeetingCalendarEvent]
}

enum MeetingCalendarTitle {
    nonisolated static let startedWithin: TimeInterval = 10 * 60
    nonisolated static let startsWithin: TimeInterval = 5 * 60

    /// The one event that started up to 10 minutes before `start` or starts within 5, else the one of them that started last; nil on a tie.
    nonisolated static func title(for events: [MeetingCalendarEvent], at start: Date) -> String? {
        let candidates = events.compactMap { event -> (title: String, start: Date)? in
            guard !event.isAllDay, !event.declined, !event.isCancelled, event.end > start,
                  event.start >= start.addingTimeInterval(-startedWithin), event.start <= start.addingTimeInterval(startsWithin),
                  let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
            return (title, event.start)
        }
        if candidates.count == 1 { return candidates[0].title }
        guard let latest = candidates.filter({ $0.start <= start }).map(\.start).max() else { return nil }
        let current = candidates.filter { $0.start == latest }
        return current.count == 1 ? current[0].title : nil
    }
}

/// A launch that must never ask for the calendar, as tests and the sandbox are.
struct NoMeetingCalendar: MeetingCalendar {
    func access() -> MeetingCalendarAccess { .refused }
    func requestAccess() async -> Bool { false }
    func events(around start: Date) async -> [MeetingCalendarEvent] { [] }
}

/// Reads events through EventKit with full access, the only kind that can read their titles.
struct EventKitMeetingCalendar: MeetingCalendar {
    func access() -> MeetingCalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .notDetermined: .notDetermined
        default: .refused
        }
    }

    func requestAccess() async -> Bool {
        (try? await EKEventStore().requestFullAccessToEvents()) ?? false
    }

    func events(around start: Date) async -> [MeetingCalendarEvent] {
        await Task.detached(priority: .userInitiated) {
            let store = EKEventStore()
            let predicate = store.predicateForEvents(
                withStart: start.addingTimeInterval(-MeetingCalendarTitle.startedWithin),
                end: start.addingTimeInterval(MeetingCalendarTitle.startsWithin),
                calendars: nil
            )
            return store.events(matching: predicate).map { event in
                MeetingCalendarEvent(
                    title: event.title,
                    start: event.startDate,
                    end: event.endDate,
                    isAllDay: event.isAllDay,
                    declined: event.attendees?.first(where: \.isCurrentUser)?.participantStatus == .declined,
                    isCancelled: event.status == .canceled
                )
            }
        }.value
    }
}
