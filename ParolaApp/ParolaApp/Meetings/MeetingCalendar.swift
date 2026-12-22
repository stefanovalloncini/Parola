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

/// An event as a meeting needs it: its title, its guests only when speaker names or upcoming meetings are asked for, and its call link and place only for upcoming meetings. Nothing else is kept from the calendar.
struct MeetingCalendarEvent: Equatable, Sendable {
    var id = ""
    var title: String?
    var start: Date
    var end: Date
    var isAllDay = false
    var declined = false
    var isCancelled = false
    var attendees: [MeetingCalendarAttendee] = []
    var link: URL?
    var location: String?
    /// You are invited and haven't declined, or you organise it, or it has no guests and sits on a calendar you can change: not a colleague's calendar you only see.
    var isMine = true
    /// It has guests, and you are neither one of them nor the organiser. Read even when the guests aren't.
    var isSomeoneElses = false
}

/// The calendar a meeting reads its title and guests from: one lookup when a take starts, and today's and tomorrow's events only while upcoming meetings are on.
protocol MeetingCalendar: Sendable {
    func access() -> MeetingCalendarAccess
    func requestAccess() async -> Bool
    /// Guests are read only when `withAttendees` is true.
    func events(around start: Date, withAttendees: Bool) async -> [MeetingCalendarEvent]
    /// Every event between the two dates, with its guests, call link and place.
    func events(from start: Date, to end: Date) async -> [MeetingCalendarEvent]
    /// Whether a change to the calendar posts `EKEventStoreChanged`.
    var postsChanges: Bool { get }
}

extension MeetingCalendar {
    func events(from start: Date, to end: Date) async -> [MeetingCalendarEvent] { [] }
    var postsChanges: Bool { false }
}

enum MeetingCalendarTitle {
    nonisolated static let startedWithin: TimeInterval = 10 * 60
    nonisolated static let startsWithin: TimeInterval = 5 * 60

    nonisolated static func title(for events: [MeetingCalendarEvent], at start: Date) -> String? {
        event(for: events, at: start).flatMap(trimmedTitle)
    }

    /// The one event that started up to 10 minutes before `start` or starts within 5, else the one of them that started last; nil on a tie. A colleague's meeting on a calendar you only see never counts.
    nonisolated static func event(for events: [MeetingCalendarEvent], at start: Date) -> MeetingCalendarEvent? {
        let candidates = events.filter { event in
            !event.isAllDay && !event.declined && !event.isCancelled && !event.isSomeoneElses && event.end > start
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
        await EventKitStore.shared.events(
            from: start.addingTimeInterval(-MeetingCalendarTitle.startedWithin),
            to: start.addingTimeInterval(MeetingCalendarTitle.startsWithin),
            withAttendees: withAttendees, withPlace: false
        )
    }

    func events(from start: Date, to end: Date) async -> [MeetingCalendarEvent] {
        await EventKitStore.shared.events(from: start, to: end, withAttendees: true, withPlace: true)
    }

    var postsChanges: Bool { true }

    fileprivate nonisolated static func event(_ event: EKEvent, withAttendees: Bool, withPlace: Bool) -> MeetingCalendarEvent {
        MeetingCalendarEvent(
            id: "\(event.calendarItemIdentifier)@\(Int(event.startDate.timeIntervalSinceReferenceDate))",
            title: event.title,
            start: event.startDate,
            end: event.endDate,
            isAllDay: event.isAllDay,
            declined: event.attendees?.first(where: \.isCurrentUser)?.participantStatus == .declined,
            isCancelled: event.status == .canceled,
            attendees: withAttendees ? attendees(of: event) : [],
            link: withPlace ? UpcomingMeetingRules.callLink(in: [event.url?.absoluteString, event.location, event.notes]) : nil,
            location: withPlace ? event.location : nil,
            isMine: isMine(event),
            isSomeoneElses: isSomeoneElses(event)
        )
    }

    private nonisolated static func isMine(_ event: EKEvent) -> Bool {
        guard let attendees = event.attendees, !attendees.isEmpty else { return event.calendar?.allowsContentModifications ?? false }
        return !isSomeoneElses(event)
    }

    private nonisolated static func isSomeoneElses(_ event: EKEvent) -> Bool {
        guard let attendees = event.attendees, !attendees.isEmpty else { return false }
        return !attendees.contains(where: \.isCurrentUser) && event.organizer?.isCurrentUser != true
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

/// One EventKit store for the app's life, as EventKit asks; the actor keeps it to one reader at a time.
private actor EventKitStore {
    static let shared = EventKitStore()

    private lazy var store = EKEventStore()

    func events(from start: Date, to end: Date, withAttendees: Bool, withPlace: Bool) -> [MeetingCalendarEvent] {
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).map {
            EventKitMeetingCalendar.event($0, withAttendees: withAttendees, withPlace: withPlace)
        }
    }
}
