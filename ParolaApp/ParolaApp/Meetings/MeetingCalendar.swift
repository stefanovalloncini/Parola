import EventKit
import Foundation
import ParolaCore

/// Whether Parola may read events from the calendar.
enum MeetingCalendarAccess: Equatable, Sendable {
    case granted
    case notDetermined
    case refused
}

/// A guest of an event, as far as naming a speaker needs it.
struct MeetingCalendarAttendee: Equatable, Sendable {
    enum Kind: Sendable {
        case person, room, resource, group, unknown
    }

    var name: String?
    var email: String?
    var kind: Kind = .person
    var isCurrentUser = false
    var declined = false
}

/// An event as a meeting needs it: its title, and its guests only when speaker names are asked for. Nothing else is kept from the calendar.
struct MeetingCalendarEvent: Equatable, Sendable {
    var title: String?
    var start: Date
    var end: Date
    var isAllDay = false
    var declined = false
    var isCancelled = false
    var attendees: [MeetingCalendarAttendee] = []
}

/// The calendar a meeting take reads its title and guests from: one lookup when the take starts, never in the background.
protocol MeetingCalendar: Sendable {
    func access() -> MeetingCalendarAccess
    func requestAccess() async -> Bool
    /// Guests are read only when `withAttendees` is true.
    func events(around start: Date, withAttendees: Bool) async -> [MeetingCalendarEvent]
}

enum MeetingCalendarTitle {
    nonisolated static let startedWithin: TimeInterval = 10 * 60
    nonisolated static let startsWithin: TimeInterval = 5 * 60

    nonisolated static func title(for events: [MeetingCalendarEvent], at start: Date) -> String? {
        event(for: events, at: start).flatMap(trimmedTitle)
    }

    /// The one event that started up to 10 minutes before `start` or starts within 5, else the one of them that started last; nil on a tie.
    nonisolated static func event(for events: [MeetingCalendarEvent], at start: Date) -> MeetingCalendarEvent? {
        let candidates = events.filter { event in
            !event.isAllDay && !event.declined && !event.isCancelled && event.end > start
                && event.start >= start.addingTimeInterval(-startedWithin) && event.start <= start.addingTimeInterval(startsWithin)
                && trimmedTitle(event) != nil
        }
        if candidates.count == 1 { return candidates[0] }
        guard let latest = candidates.filter({ $0.start <= start }).map(\.start).max() else { return nil }
        let current = candidates.filter { $0.start == latest }
        return current.count == 1 ? current[0] : nil
    }

    private nonisolated static func trimmedTitle(_ event: MeetingCalendarEvent) -> String? {
        guard let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        return title
    }
}

enum MeetingCalendarGuests {
    /// The guests who can be a speaker, in the event's order: not you, not a room, resource or group, not one who declined,
    /// and only those with a name to show; an email never stands in for one.
    nonisolated static func candidates(of event: MeetingCalendarEvent) -> [SpeakerCandidate] {
        var seen = Set<String>()
        var found: [SpeakerCandidate] = []
        for attendee in event.attendees where !attendee.isCurrentUser && !attendee.declined {
            guard attendee.kind == .person || attendee.kind == .unknown,
                  let name = attendee.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, !name.contains("@") else { continue }
            let email = attendee.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let address = email?.isEmpty == false ? email : nil
            guard seen.insert(address ?? Person.normalizedName(name)).inserted else { continue }
            found.append(SpeakerCandidate(name: name, email: address))
        }
        return found
    }
}

/// A launch that must never ask for the calendar, as tests and the sandbox are.
struct NoMeetingCalendar: MeetingCalendar {
    func access() -> MeetingCalendarAccess { .refused }
    func requestAccess() async -> Bool { false }
    func events(around start: Date, withAttendees: Bool) async -> [MeetingCalendarEvent] { [] }
}

/// Reads events through EventKit with full access, the only kind that can read their titles and guests.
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

    func events(around start: Date, withAttendees: Bool) async -> [MeetingCalendarEvent] {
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
                    isCancelled: event.status == .canceled,
                    attendees: withAttendees ? Self.attendees(of: event) : []
                )
            }
        }.value
    }

    private nonisolated static func attendees(of event: EKEvent) -> [MeetingCalendarAttendee] {
        var participants = event.attendees ?? []
        if let organizer = event.organizer, !participants.contains(where: { $0.url == organizer.url }) {
            participants.insert(organizer, at: 0)
        }
        return participants.map { participant in
            MeetingCalendarAttendee(
                name: participant.name,
                email: participant.url.scheme?.lowercased() == "mailto" ? (participant.url as NSURL).resourceSpecifier : nil,
                kind: kind(of: participant.participantType),
                isCurrentUser: participant.isCurrentUser,
                declined: participant.participantStatus == .declined
            )
        }
    }

    private nonisolated static func kind(of type: EKParticipantType) -> MeetingCalendarAttendee.Kind {
        switch type {
        case .person: .person
        case .room: .room
        case .resource: .resource
        case .group: .group
        default: .unknown
        }
    }
}
