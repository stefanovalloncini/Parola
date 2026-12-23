import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Link to Calendar Event", .timeLimit(.minutes(1)))
struct CalendarEventLinkerTests {

    private static let guests = [
        MeetingCalendarAttendee(name: "Ana Ruiz", email: "ana@example.com"), MeetingCalendarAttendee(name: "Me", isCurrentUser: true),
    ]

    private static func event(_ title: String, startsIn minutes: Double, attendees: [MeetingCalendarAttendee] = []) -> MeetingCalendarEvent {
        let start = Date().addingTimeInterval(minutes * 60)
        return MeetingCalendarEvent(id: title, title: title, start: start, end: start.addingTimeInterval(1_800), attendees: attendees)
    }

    private func makeModel(_ label: String, events: [MeetingCalendarEvent]) -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("event-link-\(label)"))
        model.calendarMeetings.calendar = FakeCalendar(events: events)
        return model
    }

    private func add(_ title: String?, source: TitleSource?, to model: AppModel) async throws -> LibraryEntry {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.")], language: "en", modelName: "stub", durationSeconds: 600
        )
        let entry = try await model.library.add(
            transcript: transcript, audioSource: nil, title: title, titleSource: source, source: .systemAudio
        )
        await model.refreshLibraryAndWait()
        return try #require(model.libraryEntry(id: entry.id))
    }

    @Test("a title someone typed stays unless they ask, while the guests are taken; undo brings both back")
    func typedTitleStays() async throws {
        let model = makeModel("typed", events: [Self.event("Design review", startsIn: -12, attendees: Self.guests)])
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        let entry = try await add("Interview with Ana", source: .user, to: model)
        let linker = model.calendarMeetings.eventLinker

        await model.calendarMeetings.askForEvent(of: entry)?.value
        #expect(linker.ask?.keepsTitle == true)
        await linker.link()?.value
        let kept = try await model.library.load(entry.id).entry
        #expect(kept.title == "Interview with Ana")
        #expect(kept.manifest.titleSource == .user)
        #expect(kept.speakerCandidates == [SpeakerCandidate(name: "Ana Ruiz", email: "ana@example.com")])

        await model.refreshLibraryAndWait()
        await model.calendarMeetings.askForEvent(of: kept)?.value
        linker.ask?.replacesTitle = true
        await linker.link()?.value
        #expect(try await model.library.load(entry.id).entry.title == "Design review")

        undo.undo()
        let restored = await waitUntil { (try? await model.library.load(entry.id).entry.title) == "Interview with Ana" }
        #expect(restored)
    }

    @Test("a name Parola made up gives way to the nearest event's title")
    func madeUpNameGivesWay() async throws {
        let model = makeModel("made-up", events: [
            Self.event("Lunch", startsIn: 90), Self.event("Standup", startsIn: -11), Self.event("Yesterday", startsIn: -600),
        ])
        let entry = try await add(AppModel.liveRecordingTitle(category: .meeting, endedAt: Date()), source: nil, to: model)
        let linker = model.calendarMeetings.eventLinker

        await model.calendarMeetings.askForEvent(of: entry)?.value
        guard case .read(let events) = linker.ask?.events else {
            Issue.record("the events were not read")
            return
        }
        #expect(events.map(\.title) == ["Standup", "Lunch", "Yesterday"])
        #expect(linker.ask?.keepsTitle == false)
        await linker.link()?.value

        #expect(try await model.library.load(entry.id).entry.title == "Standup")
    }

    @Test("only a name Parola wrote counts as made up: a file's own name and an old typed title don't", arguments: [
        ("Meeting 22 Dec 2026 at 10:30", EntrySource.systemAudio, true),
        ("Recording 22 Dec 2026 at 10:30 (not transcribed)", .microphone, true),
        ("Meeting 3 with Ana", .systemAudio, false),
        ("Board meeting 22 Dec 2026 at 10:30", .systemAudio, false),
        ("", .microphone, true),
        ("", .file, false),
    ])
    func madeUpNames(title: String, source: EntrySource, madeUp: Bool) {
        var manifest = ParolaDocument.Manifest(originalAudioName: "interview.m4a", modelName: "stub", language: "en")
        manifest.title = title.isEmpty ? nil : title
        manifest.source = source
        let entry = LibraryEntry(id: "a", bundleURL: URL(fileURLWithPath: "/tmp/a.parola"), manifest: manifest)
        #expect(CalendarEventRules.nameIsMadeUp(entry) == madeUp)
    }
}
