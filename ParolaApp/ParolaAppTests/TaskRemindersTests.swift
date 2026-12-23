import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// Reminders the test writes to: what was added and where, with the requests for access counted.
final class FakeReminders: ReminderStore {
    private struct Written {
        let reminder: NewReminder
        let list: ReminderList.ID
    }

    private struct State {
        var access: ReminderAccess
        var requests = 0
        var added: [Written] = []
    }

    private let state: OSAllocatedUnfairLock<State>
    /// Runs while macOS would be asking for access.
    private let whileAsking: @MainActor @Sendable () -> Void

    init(access: ReminderAccess, whileAsking: @escaping @MainActor @Sendable () -> Void = {}) {
        state = OSAllocatedUnfairLock(initialState: State(access: access))
        self.whileAsking = whileAsking
    }

    var requests: Int { state.withLock { $0.requests } }
    var written: [NewReminder] { state.withLock { $0.added.map(\.reminder) } }
    var titles: [String] { state.withLock { $0.added.map(\.reminder.title) } }
    var days: [DateComponents?] { state.withLock { $0.added.map(\.reminder.day) } }
    var usedLists: Set<ReminderList.ID> { state.withLock { Set($0.added.map(\.list)) } }

    func access() -> ReminderAccess { state.withLock { $0.access } }

    func requestAccess() async -> Bool {
        await whileAsking()
        state.withLock { state in
            state.requests += 1
            state.access = .granted
        }
        return true
    }

    func lists() async -> [ReminderList] {
        [ReminderList(id: "home", name: "Home"), ReminderList(id: "work", name: "Work")]
    }

    func tasksAdded(from entry: LibraryEntry.ID) async -> Set<String>? {
        state.withLock { state in Set(state.added.compactMap { ReminderLink.task(in: $0.reminder.link, of: entry) }) }
    }

    func add(_ reminders: [NewReminder], to list: ReminderList.ID) async throws {
        state.withLock { state in state.added += reminders.map { Written(reminder: $0, list: list) } }
    }
}

@MainActor
@Suite("Task reminders", .timeLimit(.minutes(1)))
struct TaskRemindersTests {
    private static let items = [
        ActionItem(assignee: "Ana", task: "Send the budget", dueDate: "2 March 2099"),
        ActionItem(assignee: "Marco", task: "Book the room", dueDate: "next week"),
        ActionItem(task: "Call the client"),
    ]

    private func makeEntry(_ label: String, saying text: String = "Hello.") async throws -> (model: AppModel, entry: LibraryEntry) {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("task-reminders-\(label)"))
        await model.peopleController.addPerson(named: "Ana Ruiz")
        let me = try #require(model.peopleController.person(named: "Ana Ruiz"))
        await model.peopleController.setMePerson(me.id)
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: text)], language: "en", modelName: "stub", durationSeconds: 60
        )
        let entry = try await model.library.add(transcript: transcript, audioSource: nil, title: "Budget review", source: .microphone)
        await model.refreshLibraryAndWait()
        return (model, try #require(model.libraryEntry(id: entry.id)))
    }

    @Test("with personal data hidden, no part of a reminder holds it, and the task is still known as added")
    func hidesPersonalData() async throws {
        let (model, entry) = try await makeEntry("hidden")
        model.settings.hidesPersonalData = true
        model.settings.personalDataWords = "Budget review"
        let store = FakeReminders(access: .granted)
        let reminders = model.delivery.reminders
        reminders.store = store
        let items = [ActionItem(assignee: "Marco", task: "Call Ana Ruiz on 212 555 0147"), ActionItem(task: "Book the room")]

        await reminders.open(items, of: entry.id, from: .inspector)?.value
        #expect(reminders.ask?.hides == true)
        reminders.tick(0, true)
        await reminders.add()?.value
        let reminder = try #require(store.written.first)
        let whole = reminder.title + reminder.note + (reminder.link.absoluteString.removingPercentEncoding ?? "")
        for words in ["Ana", "Ruiz", "0147", "Budget review"] { #expect(!whole.contains(words), "\(whole)") }
        #expect(reminder.title == "Call [NAME 1] on [PHONE]")
        #expect(reminders.outcome?.hidden?.byKind[.name] == 1)

        await reminders.open(items, of: entry.id, from: .inspector)?.value
        #expect(reminders.ask?.tasks.map(\.isAdded) == [true, false])
    }

    @Test("a name and a number only the transcript explains are hidden in a reminder too")
    func hidesWhatTheTranscriptSays() async throws {
        let (model, entry) = try await makeEntry("hidden-whole", saying: "My name is Dario Pautasso. My phone number is 4 5 5, 0 1 9 2, 8.")
        model.settings.hidesPersonalData = true
        let store = FakeReminders(access: .granted)
        let reminders = model.delivery.reminders
        reminders.store = store
        await reminders.open([ActionItem(task: "Give Pautasso 45501928")], of: entry.id, from: .inspector)?.value
        reminders.tick(0, true)
        await reminders.add()?.value
        #expect(store.titles == ["Give [NAME 1] [PHONE]"])
    }

    @Test("only the ticked tasks are written, once, and access is asked at the first Add")
    func onlyTickedOnce() async throws {
        let (model, entry) = try await makeEntry("ticked")
        let store = FakeReminders(access: .notDetermined)
        let reminders = model.delivery.reminders
        reminders.store = store

        await reminders.open(Self.items, of: entry.id, from: .inspector)?.value
        #expect(reminders.ask?.tasks.map(\.isTicked) == [true, false, false], "only the task of the person marked as you")
        #expect(store.requests == 0)
        let first = reminders.add()
        let second = reminders.add()
        #expect(second == nil, "a second press while the first one writes")
        await first?.value
        #expect(store.requests == 1)
        #expect(store.titles == ["Send the budget"])
        #expect(store.days.first??.day == 2)
        #expect(store.usedLists == ["home"])
        #expect(reminders.ask == nil)

        await reminders.open(Self.items, of: entry.id, from: .inspector)?.value
        #expect(reminders.ask?.tasks.map(\.isAdded) == [true, false, false])
        #expect(reminders.ask?.canAdd == false)
        reminders.tick(0, true)
        reminders.tick(1, true)
        reminders.ask?.listID = "work"
        await reminders.add()?.value
        #expect(store.titles == ["Send the budget", "Book the room (next week)"])
        #expect(store.days.last == .some(nil), "a due text that isn't one day stays in the words")
        #expect(store.usedLists == ["home", "work"])
    }

    @Test("a sheet closed while macOS asks for access adds nothing")
    func closedWhileAsking() async throws {
        let (model, entry) = try await makeEntry("closed")
        let reminders = model.delivery.reminders
        let store = FakeReminders(access: .notDetermined) { reminders.ask = nil }
        reminders.store = store

        reminders.open(Self.items, of: entry.id, from: .summary)
        await reminders.add()?.value

        #expect(store.requests == 1)
        #expect(store.titles.isEmpty)
    }

    @Test("a due text becomes a date only when it can be one day, counted from the recording", arguments: [
        ("Friday", "2026-12-25"), ("entro venerdì", "2026-12-25"), ("tomorrow", "2026-12-24"), ("2 March", "2027-03-02"),
        ("March 2nd, 2027", "2027-03-02"), ("Freitag, 1. Januar", "2027-01-01"), ("2026-12-31", "2026-12-31"),
        ("Wednesday", nil), ("next Friday", nil), ("before Friday", nil), ("Friday morning", nil), ("Friday or Monday", nil),
        ("2 or 3 March", nil), ("Monday, 2 March", nil), ("20 December", nil), ("30 February", nil), ("2/3", nil), ("March", nil),
        ("next week", nil), ("EOD", nil), ("", nil),
    ] as [(String, String?)])
    func dueTexts(text: String, expected: String?) throws {
        let calendar = DueDay.calendar
        let recorded = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 15)))
        let day = DueDay.read(text, recordedOn: [recorded])
        let parts = day.map { calendar.dateComponents([.year, .month, .day], from: $0) }
        let read = parts.map { String(format: "%04d-%02d-%02d", $0.year ?? 0, $0.month ?? 0, $0.day ?? 0) }
        #expect(read == expected)
    }

    @Test("with the recording's day unknown, or midnight inside it, a text that counts from it isn't read")
    func unknownDay() throws {
        let calendar = DueDay.calendar
        let evening = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 23)))
        #expect(DueDay.read("Friday", recordedOn: []) == nil)
        #expect(DueDay.read("2 March 2027", recordedOn: []) != nil)
        #expect(DueDay.read("tomorrow", recordedOn: [evening, evening.addingTimeInterval(7_200)]) == nil)
        #expect(DueDay.read("Friday", recordedOn: [evening, evening.addingTimeInterval(7_200)]) != nil)
    }

    @Test("only a normal launch of the app reaches Reminders")
    func onlyANormalLaunch() throws {
        let sandbox = try #require(AppBootstrap.test(from: ["Parola", "--test-mode"]))
        let host = try #require(AppBootstrap.testHost(environment: ["XCTestConfigurationFilePath": ""]))
        let testModeWithEverything = AppBootstrap(mode: .test, sideEffects: BootstrapSideEffect.all, filePicker: TestFilePicker())
        #expect(TaskReminders.reachesReminders(AppBootstrap(mode: .normal, sideEffects: BootstrapSideEffect.all, filePicker: TestFilePicker())))
        for bootstrap in [sandbox, host, testModeWithEverything] {
            #expect(!TaskReminders.reachesReminders(bootstrap))
        }
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("task-reminders-none"))
        #expect(model.delivery.reminders.store is NoReminderStore)
    }
}
