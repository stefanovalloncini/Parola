import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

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
}
