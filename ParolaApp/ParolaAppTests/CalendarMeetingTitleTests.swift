import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// A calendar the test writes: its access, its answer to the request, and its events, with the lookups counted.
final class FakeCalendar: MeetingCalendar {
    private struct State {
        var access: MeetingCalendarAccess
        var grants: Bool
        var events: [MeetingCalendarEvent]
        var requests = 0
        var lookups = 0
        var attendeeLookups = 0
    }

    private let state: OSAllocatedUnfairLock<State>

    init(access: MeetingCalendarAccess = .granted, grants: Bool = true, events: [MeetingCalendarEvent] = []) {
        state = OSAllocatedUnfairLock(initialState: State(access: access, grants: grants, events: events))
    }

    var requests: Int { state.withLock { $0.requests } }
    var lookups: Int { state.withLock { $0.lookups } }
    var attendeeLookups: Int { state.withLock { $0.attendeeLookups } }

    func access() -> MeetingCalendarAccess { state.withLock { $0.access } }

    func requestAccess() async -> Bool {
        state.withLock { state in
            state.requests += 1
            if state.grants { state.access = .granted }
            return state.grants
        }
    }

    func events(around start: Date, withAttendees: Bool) async -> [MeetingCalendarEvent] {
        state.withLock { state in
            state.lookups += 1
            if withAttendees { state.attendeeLookups += 1 }
            return withAttendees ? state.events : state.events.map { var event = $0; event.attendees = []; return event }
        }
    }

    func events(from start: Date, to end: Date) async -> [MeetingCalendarEvent] {
        state.withLock { $0.events.filter { $0.end > start && $0.start < end } }
    }
}

@MainActor
@Suite("Calendar meeting title")
struct CalendarMeetingTitleTests {
    private static let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private static func event(
        _ title: String?, startsIn minutes: Double, lasting length: Double = 30, allDay: Bool = false, declined: Bool = false,
        cancelled: Bool = false
    ) -> MeetingCalendarEvent {
        let begins = start.addingTimeInterval(minutes * 60)
        return MeetingCalendarEvent(
            title: title, start: begins, end: begins.addingTimeInterval(length * 60), isAllDay: allDay, declined: declined,
            isCancelled: cancelled
        )
    }

    @Test("the one event under way names the meeting; all-day, declined, cancelled, untitled and far-off events don't count")
    func oneEventNamesIt() {
        let noise = [
            Self.event("Holiday", startsIn: -60, lasting: 24 * 60, allDay: true),
            Self.event("Skipped", startsIn: -2, declined: true),
            Self.event("Called off", startsIn: -1, cancelled: true),
            Self.event("  ", startsIn: 0),
            Self.event(nil, startsIn: 1),
            Self.event("Earlier", startsIn: -30),
            Self.event("Later", startsIn: 20),
            Self.event("Over", startsIn: -9, lasting: 5),
        ]
        #expect(MeetingCalendarTitle.title(for: noise + [Self.event("Design review", startsIn: -8)], at: Self.start) == "Design review")
        #expect(MeetingCalendarTitle.title(for: noise + [Self.event("Standup", startsIn: 4)], at: Self.start) == "Standup")
        #expect(MeetingCalendarTitle.title(for: noise, at: Self.start) == nil)
    }

    @Test("of several, the one that started last is the current one; a tie or only upcoming ones name nothing")
    func severalEvents() {
        let started = [Self.event("Planning", startsIn: -9), Self.event("Sync", startsIn: -1), Self.event("Next", startsIn: 3)]
        #expect(MeetingCalendarTitle.title(for: started, at: Self.start) == "Sync")
        let tie = [Self.event("One", startsIn: -2), Self.event("Two", startsIn: -2)]
        #expect(MeetingCalendarTitle.title(for: tie, at: Self.start) == nil)
        let upcoming = [Self.event("Soon", startsIn: 2), Self.event("Sooner", startsIn: 1)]
        #expect(MeetingCalendarTitle.title(for: upcoming, at: Self.start) == nil)
    }

    @Test("a colleague's meeting on a shared calendar never names yours, nor ties with it")
    func colleaguesMeetingNamesNothing() {
        var review = Self.event("Salary review", startsIn: 0)
        review.isSomeoneElses = true
        #expect(MeetingCalendarTitle.event(for: [review], at: Self.start) == nil)
        #expect(MeetingCalendarTitle.title(for: [review, Self.event("Sync", startsIn: 0)], at: Self.start) == "Sync")
    }

    func meetingModel(_ label: String, calendar: FakeCalendar, on: Bool = true) throws -> AppModel {
        let model = makeRecordingModel("calendar-title-\(label)")
        model.settings.useStreaming = false
        model.settings.meetingRecordsMicrophone = false
        model.settings.meetingLiveTranscript = false
        model.calendarMeetings.calendar = calendar
        model.settings.meetingTitlesFromCalendar = on
        try FileManager.default.createDirectory(at: model.inflightRecordingsURL, withIntermediateDirectories: true)
        let file = try makeTakeWAV("calendar-title", seconds: 1, in: model.inflightRecordingsURL, prefix: "parola-system")
        model.takeCaptureOverride = { _ in DeletingCapture(file: file) }
        return model
    }

    static func underWay(_ title: String, attendees: [MeetingCalendarAttendee] = []) -> MeetingCalendarEvent {
        let now = Date()
        return MeetingCalendarEvent(
            title: title, start: now.addingTimeInterval(-120), end: now.addingTimeInterval(1_800), attendees: attendees
        )
    }

    @Test("a meeting take takes the event's title as a given one, so it lands with the entry")
    func meetingTakesTheTitle() async throws {
        let calendar = FakeCalendar(events: [Self.underWay("Design review")])
        let model = try meetingModel("named", calendar: calendar)
        model.startMeetingRecording()

        let named = await waitUntil(timeoutMs: 5_000) { model.recording?.title == "Design review" }
        #expect(named)
        #expect(model.recording?.titleSource == .user)
        #expect(model.annotations(of: model.recording?.takeID).typedTitle == "Design review")
        #expect(calendar.lookups == 1)
        await model.discardTake()
        await waitUntil { !model.recordingActive }
    }

    @Test("a typed title wins, and a switch that is off, or a note, reads nothing")
    func typedTitleWinsAndOffReadsNothing() async throws {
        let calendar = FakeCalendar(events: [Self.underWay("Design review")])
        let typed = try meetingModel("typed", calendar: calendar)
        typed.startMeetingRecording()
        typed.renameTake("My own name")
        await waitUntil { typed.recording?.state == .recording }
        await settle()
        #expect(typed.recording?.title == "My own name")
        await typed.discardTake()
        await waitUntil { !typed.recordingActive }

        let off = FakeCalendar(events: [Self.underWay("Design review")])
        let offModel = try meetingModel("off", calendar: off, on: false)
        offModel.startMeetingRecording()
        await waitUntil { offModel.recording?.state == .recording }
        await settle()
        #expect(off.lookups == 0)
        #expect(offModel.recording?.titleSource == nil)
        await offModel.discardTake()
        await waitUntil { !offModel.recordingActive }

        let note = FakeCalendar(events: [Self.underWay("Design review")])
        let noteModel = try meetingModel("note", calendar: note)
        noteModel.startRecording(source: .microphone)
        await waitUntil { noteModel.recording?.state == .recording }
        await settle()
        #expect(note.lookups == 0)
        await noteModel.discardTake()
        await waitUntil { !noteModel.recordingActive }
    }

    @Test("plain Mac audio, filed as a meeting by default, reads nothing; a call's own take reads the calendar")
    func onlyMeetingRecordingsRead() async throws {
        let calendar = FakeCalendar(events: [Self.underWay("Lunch")])
        let plain = try meetingModel("plain", calendar: calendar)
        plain.startRecording(source: .systemAudio)
        await waitUntil { plain.recording?.state == .recording }
        await settle()
        #expect(plain.activeTake?.category == .meeting)
        #expect(calendar.lookups == 0)
        #expect(plain.recording?.titleSource == nil)
        await plain.discardTake()
        await waitUntil { !plain.recordingActive }

        let called = FakeCalendar(events: [Self.underWay("Design review")])
        let call = try meetingModel("call", calendar: called)
        call.settings.meetingAutoRecord = true
        call.meetingDetector.isEnabled = true
        call.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        let named = await waitUntil(timeoutMs: 5_000) { call.recording?.title == "Design review" }
        #expect(named)
        await call.discardTake()
        await waitUntil { !call.recordingActive }
    }

    @Test("turning the switch on asks for access; a refusal turns it back off with a line saying where to allow it")
    func switchAsksForAccess() async {
        let refusing = FakeCalendar(access: .notDetermined, grants: false)
        let model = makeRecordingModel("calendar-title-refused")
        model.calendarMeetings.calendar = refusing
        model.calendarMeetings.setTitlesFromCalendar(true)
        let off = await waitUntil(timeoutMs: 5_000) { !model.settings.meetingTitlesFromCalendar }
        #expect(off)
        #expect(refusing.requests == 1)
        #expect(model.calendarMeetings.accessNote == AppModel.calendarAccessOffMessage())

        let granting = FakeCalendar(access: .notDetermined, grants: true)
        model.calendarMeetings.calendar = granting
        model.calendarMeetings.setTitlesFromCalendar(true)
        #expect(model.calendarMeetings.accessNote == nil)
        await waitUntil(timeoutMs: 5_000) { granting.requests == 1 }
        await settle()
        #expect(model.settings.meetingTitlesFromCalendar)

        let restricted = FakeCalendar(access: .refused)
        model.settings.meetingTitlesFromCalendar = false
        model.calendarMeetings.calendar = restricted
        model.calendarMeetings.setTitlesFromCalendar(true)
        await waitUntil(timeoutMs: 5_000) { !model.settings.meetingTitlesFromCalendar }
        #expect(restricted.requests == 0, "a refusal already given is not asked again")
    }

    @Test("a switch left on after access was taken back says so when the pane shows, without asking")
    func lostAccessIsNoted() {
        let revoked = FakeCalendar(access: .refused)
        let model = makeRecordingModel("calendar-title-revoked")
        model.calendarMeetings.calendar = revoked
        model.calendarMeetings.noteLostAccess()
        #expect(model.calendarMeetings.accessNote == nil, "a switch that is off says nothing")

        model.settings.meetingTitlesFromCalendar = true
        model.calendarMeetings.noteLostAccess()
        #expect(model.calendarMeetings.accessNote == AppModel.calendarAccessOffMessage())
        #expect(model.settings.meetingTitlesFromCalendar)
        #expect(revoked.requests == 0)

        model.calendarMeetings.accessNote = nil
        model.calendarMeetings.calendar = FakeCalendar(access: .notDetermined)
        model.calendarMeetings.noteLostAccess()
        #expect(model.calendarMeetings.accessNote == nil)
    }

    @Test("a test launch never reaches the real calendar")
    func testLaunchHasNoCalendar() {
        let model = makeRecordingModel("calendar-title-none")
        #expect(model.calendarMeetings.calendar is NoMeetingCalendar)
        #expect(!model.settings.meetingTitlesFromCalendar)
    }
}

@MainActor
@Suite("Calendar speaker names")
struct CalendarSpeakerNameTests {
    @Test("guests are offered without you, rooms, resources, groups, those who declined, or anyone shown only by email")
    func guestFiltering() {
        let event = MeetingCalendarEvent(title: "Sync", start: Date(), end: Date(), attendees: [
            MeetingCalendarAttendee(name: "Me Myself", email: "me@example.com", isCurrentUser: true),
            MeetingCalendarAttendee(name: "Anna Ferri", email: "Anna@Example.com"),
            MeetingCalendarAttendee(name: "Room 4", email: "room4@example.com", kind: .room),
            MeetingCalendarAttendee(name: "Projector", kind: .resource),
            MeetingCalendarAttendee(name: "Team list", kind: .group),
            MeetingCalendarAttendee(name: "Luca Neri", email: "luca@example.com", declined: true),
            MeetingCalendarAttendee(name: "sam@example.com", email: "sam@example.com"),
            MeetingCalendarAttendee(name: nil, email: "nobody@example.com"),
            MeetingCalendarAttendee(name: "Bo Kim", kind: .unknown),
            MeetingCalendarAttendee(name: "Anna F.", email: "anna@example.com"),
        ])
        let guests = MeetingCalendarGuests.candidates(of: event)
        #expect(guests == [SpeakerCandidate(name: "Anna Ferri", email: "anna@example.com"), SpeakerCandidate(name: "Bo Kim")])
    }

    @Test("a guest is a known person by email first, then by exactly the same name")
    func matchingKnownPeople() {
        let byEmail = Person(name: "Annie", emails: ["anna@example.com"])
        let byName = Person(name: "Anna Ferri")
        let people = [byName, byEmail]
        #expect(AppModel.person(for: SpeakerCandidate(name: "Anna Ferri", email: "ANNA@example.com"), in: people)?.id == byEmail.id)
        #expect(AppModel.person(for: SpeakerCandidate(name: "anna ferri ", email: "other@example.com"), in: people)?.id == byName.id)
        #expect(AppModel.person(for: SpeakerCandidate(name: "Anna"), in: people) == nil)
    }

    @Test("the picker lists the guests first in the event's order, known ones as themselves, then everyone else once")
    func choiceOrdering() {
        let luca = Person(name: "Luca", usageCount: 9)
        let anna = Person(name: "Anna Ferri", usageCount: 1, emails: ["anna@example.com"])
        let bo = Person(name: "Bo", usageCount: 3)
        let guests = [SpeakerCandidate(name: "Zed New", email: "zed@example.com"), SpeakerCandidate(name: "A. Ferri", email: "anna@example.com")]
        let choices = AppModel.speakerChoices(guests: guests, people: [luca, bo, anna])
        #expect(choices.map(\.name) == ["Zed New", "Anna Ferri", "Luca", "Bo"])
        #expect(choices.map(\.fromCalendar) == [true, true, false, false])
        #expect(choices[0].person == nil)
        #expect(choices[1].person?.id == anna.id)

        let typed = AppModel.speakerChoices(guests: guests, people: [luca, bo, anna], typed: "e")
        #expect(typed.map(\.name) == ["Zed New", "Anna Ferri"])
    }

    @Test("with the switch off the guest list is never read; on, the take keeps its guests and the entry lands with them")
    func switchGatesTheGuests() async throws {
        let attendees = [MeetingCalendarAttendee(name: "Anna Ferri", email: "anna@example.com")]
        let off = FakeCalendar(events: [CalendarMeetingTitleTests.underWay("Design review", attendees: attendees)])
        let offModel = try CalendarMeetingTitleTests().meetingModel("guests-off", calendar: off)
        offModel.startMeetingRecording()
        await waitUntil(timeoutMs: 5_000) { offModel.recording?.title == "Design review" }
        #expect(off.lookups == 1)
        #expect(off.attendeeLookups == 0)
        #expect(offModel.recording?.speakerCandidates == [])
        await offModel.discardTake()
        await waitUntil { !offModel.recordingActive }

        let on = FakeCalendar(events: [CalendarMeetingTitleTests.underWay("Design review", attendees: attendees)])
        let onModel = try CalendarMeetingTitleTests().meetingModel("guests-on", calendar: on, on: false)
        onModel.settings.meetingSpeakersFromCalendar = true
        onModel.startMeetingRecording()
        let kept = await waitUntil(timeoutMs: 5_000) { onModel.recording?.speakerCandidates.isEmpty == false }
        #expect(kept)
        #expect(on.attendeeLookups == 1)
        #expect(onModel.recording?.titleSource == nil, "the title switch is off")
        #expect(onModel.annotations(of: onModel.recording?.takeID).speakerCandidates == [SpeakerCandidate(name: "Anna Ferri", email: "anna@example.com")])
        await onModel.discardTake()
        await waitUntil { !onModel.recordingActive }
    }
}
