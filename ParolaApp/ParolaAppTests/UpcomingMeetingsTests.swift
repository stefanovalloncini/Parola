import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// The app around the calendar's meetings: no take, no call prompt, and Record only counted.
@MainActor
private final class PromptHost: CalendarMeetingsHost {
    var meetingDetectedApp: String?
    var meetingPromptMayShow = true
    var meetingNotifier: MeetingNotifier? { nil }
    let meetingDetector = MeetingDetector(onDetected: { _ in })
    var recordingActive = false
    var recording: RecordingSession? { nil }
    var starts = 0

    func startMeetingRecording() { starts += 1 }
    func startMeetingRecording(appName: String, automatically: Bool) { starts += 1 }
    func renameTake(_ title: String) {}
    func updateSession(of takeID: Int?, _ change: (inout RecordingSession) -> Void) {}
}

@MainActor
private final class StandInClock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

@MainActor
@Suite("Upcoming meetings")
struct UpcomingMeetingsTests {
    private static let anna = MeetingCalendarAttendee(name: "Anna Ferri", email: "anna@example.com")
    private static let me = MeetingCalendarAttendee(name: "Me", isCurrentUser: true)
    private static let room = MeetingCalendarAttendee(name: "Room 4", kind: .room)

    private static func event(
        link: URL? = nil, location: String? = nil, attendees: [MeetingCalendarAttendee] = [], allDay: Bool = false,
        declined: Bool = false, cancelled: Bool = false
    ) -> MeetingCalendarEvent {
        let now = Date()
        return MeetingCalendarEvent(
            id: "sync", title: "Design review", start: now.addingTimeInterval(-30), end: now.addingTimeInterval(1_800),
            isAllDay: allDay, declined: declined, isCancelled: cancelled, attendees: attendees, link: link, location: location
        )
    }

    @Test("a call link, a guest or a meeting app as the place makes a meeting; all-day, declined, cancelled and solo events don't")
    func whichEventsAreMeetings() {
        let link = UpcomingMeetingRules.callLink(in: [nil, "Room 4", "Agenda https://example.com/doc\nJoin: https://us02web.zoom.us/j/123?pwd=x"])
        #expect(link?.host() == "us02web.zoom.us")
        #expect(UpcomingMeetingRules.callLink(in: ["https://example.com/doc"]) == nil)

        #expect(UpcomingMeetingRules.isMeeting(Self.event(link: link)))
        #expect(UpcomingMeetingRules.isMeeting(Self.event(attendees: [Self.me, Self.anna])))
        #expect(UpcomingMeetingRules.isMeeting(Self.event(location: "Microsoft Teams Meeting")))
        #expect(!UpcomingMeetingRules.isMeeting(Self.event(location: "Office", attendees: [Self.me, Self.room])))
        #expect(!UpcomingMeetingRules.isMeeting(Self.event(link: link, allDay: true)))
        #expect(!UpcomingMeetingRules.isMeeting(Self.event(link: link, attendees: [Self.anna], declined: true)))
        #expect(!UpcomingMeetingRules.isMeeting(Self.event(link: link, attendees: [Self.anna], cancelled: true)))
    }

    private func model(_ label: String) -> AppModel {
        let model = makeRecordingModel("upcoming-\(label)")
        model.calendarMeetings.calendar = FakeCalendar(events: [Self.event(attendees: [Self.anna])])
        model.settings.upcomingMeetingsFromCalendar = true
        model.meetingDetector.isEnabled = true
        return model
    }

    @Test("a call that starts with a calendar meeting gives one prompt, whichever is seen first")
    func oneMeetingOnePrompt() async throws {
        let eventFirst = model("event-first")
        await eventFirst.calendarMeetings.refresh()
        #expect(eventFirst.calendarMeetings.starting?.meeting.title == "Design review")
        eventFirst.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        #expect(eventFirst.meetingDetectedApp == nil)
        #expect(eventFirst.calendarMeetings.starting?.callApp == "Zoom")

        let callFirst = model("call-first")
        callFirst.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        #expect(callFirst.meetingDetectedApp == "Zoom")
        await callFirst.calendarMeetings.refresh()
        #expect(callFirst.meetingDetectedApp == nil)
        let starting = try #require(callFirst.calendarMeetings.starting)
        #expect(starting.meeting.title == "Design review")
        #expect(starting.callApp == "Zoom")
    }

    @Test("a meeting takes only a call that can be its own: a browser's for a link no app opens, one begun beside it when it names no service")
    func unrelatedCallsStayOut() throws {
        let now = Date()
        let hourAgo = now.addingTimeInterval(-3_600)
        let browserOnly = try #require(UpcomingMeeting(Self.event(link: URL(string: "https://whereby.com/review"), attendees: [Self.anna])))
        #expect(!browserOnly.accepts(call: "Discord", startedAt: now))
        #expect(browserOnly.accepts(call: "Chrome", startedAt: hourAgo))
        let faceTime = try #require(UpcomingMeeting(Self.event(link: URL(string: "https://facetime.apple.com/join#v=1"))))
        #expect(faceTime.accepts(call: "FaceTime", startedAt: now))
        #expect(!faceTime.accepts(call: "Discord", startedAt: now))
        let inPerson = try #require(UpcomingMeeting(Self.event(location: "Room 4", attendees: [Self.anna])))
        #expect(!inPerson.accepts(call: "Discord", startedAt: hourAgo))
        #expect(inPerson.accepts(call: "Zoom", startedAt: now))
    }

    @Test("a meeting's prompt lasts its five minutes: after them Record does nothing and a call asks for itself")
    func promptEndsWithItsWindow() async throws {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let workshop = MeetingCalendarEvent(
            id: "workshop", title: "Workshop", start: start, end: start.addingTimeInterval(5 * 3_600), attendees: [Self.anna]
        )
        let settings = UserSettings(defaults: temporaryDefaults())
        settings.upcomingMeetingsFromCalendar = true
        let clock = StandInClock(start.addingTimeInterval(30))
        let meetings = CalendarMeetings(
            calendar: FakeCalendar(events: [workshop]), settings: settings, clock: ContinuousClock(), standIns: .init(now: { clock.now })
        )
        let host = PromptHost()
        meetings.connect(to: host)

        await meetings.refresh()
        #expect(meetings.starting?.meeting.title == "Workshop")

        clock.now = start.addingTimeInterval(6 * 60)
        meetings.recordStarting()
        #expect(host.starts == 0)
        #expect(meetings.starting == nil)
        #expect(!meetings.takesCall("Zoom"), "a call after the window raises its own prompt")
        withExtendedLifetime(host) {}
    }

    @Test("Join & Record starts one take, for its own call, and none after Cancel or once its time is up")
    func joinRecordsItsOwnCallOnce() async throws {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let link = try #require(URL(string: "https://us02web.zoom.us/j/123"))
        let review = MeetingCalendarEvent(
            id: "review", title: "Design review", start: start, end: start.addingTimeInterval(3_600), attendees: [Self.anna], link: link
        )
        let settings = UserSettings(defaults: temporaryDefaults())
        settings.upcomingMeetingsFromCalendar = true
        let clock = StandInClock(start.addingTimeInterval(-300))
        var opened: [URL] = []
        let meetings = CalendarMeetings(
            calendar: FakeCalendar(events: [review]), settings: settings, clock: ContinuousClock(),
            standIns: .init(now: { clock.now }, openLink: { opened.append($0); return true })
        )
        let host = PromptHost()
        host.meetingDetector.isEnabled = true
        meetings.connect(to: host)
        await meetings.refresh()
        let meeting = try #require(meetings.upcoming.first)

        func callStarts(_ bundleID: String, _ name: String) -> Bool {
            host.meetingDetector.simulateStart(bundleID: bundleID, host: nil)
            defer { host.meetingDetector.simulateEnd(bundleID: bundleID, playing: false) }
            return meetings.recordsJoined(name)
        }

        #expect(!callStarts("us.zoom.xos", "Zoom"), "nothing records before the press")
        meetings.join(meeting)
        #expect(opened == [link])
        #expect(host.starts == 0)
        #expect(!callStarts("com.hnc.Discord", "Discord"))
        #expect(meetings.joining?.meeting.id == "review")
        #expect(callStarts("us.zoom.xos", "Zoom"))
        #expect(!callStarts("us.zoom.xos", "Zoom"), "a second call is not the one that was asked for")
        #expect(host.starts == 1)

        meetings.join(meeting)
        meetings.stopJoining()
        #expect(!callStarts("us.zoom.xos", "Zoom"))

        meetings.join(meeting)
        clock.now = start.addingTimeInterval(UpcomingMeetingRules.joinWindow)
        #expect(!callStarts("us.zoom.xos", "Zoom"))

        meetings.join(meeting)
        meetings.takeStarted()
        #expect(!callStarts("us.zoom.xos", "Zoom"), "another take ends the wait")
        #expect(host.starts == 1)
        withExtendedLifetime(host) {}
    }
}
