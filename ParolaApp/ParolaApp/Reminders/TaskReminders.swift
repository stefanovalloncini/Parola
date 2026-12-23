import Foundation
import Observation
import ParolaCore

/// A task as Add to Reminders lists it.
struct ReminderTask: Identifiable, Equatable {
    let id: Int
    let owner: String?
    /// The task without its owner, and without its due text where that could be told apart. A reminder is found again by it.
    let text: String
    let due: String?
    /// The one day `due` reads as, until it is taken off.
    var day: Date?
    var isTicked: Bool
    var isAdded = false

    /// The day has a place of its own in a reminder; any other due text stays in the words.
    var title: String {
        guard let due, day == nil, !text.localizedStandardContains(due) else { return text }
        return "\(text) (\(due))"
    }

    init?(_ item: ActionItem, id: Int, isMine: Bool, recordedOn days: [Date]) {
        let said = item.task.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty else { return nil }
        self.id = id
        owner = item.assignee
        isTicked = isMine
        if let due = item.dueDate {
            text = said
            self.due = due
            day = DueDay.read(due, recordedOn: days)
        } else if let ending = Self.dayAtTheEnd(of: said, recordedOn: days) {
            text = ending.task
            due = ending.due
            day = ending.day
        } else {
            text = said
            due = nil
            day = nil
        }
    }

    /// "Send the budget (Friday)", the form a summary writes a task in. Brackets that hold anything but a day stay in the task.
    private static func dayAtTheEnd(of said: String, recordedOn days: [Date]) -> (task: String, due: String, day: Date)? {
        guard said.last == ")", let open = said.lastIndex(of: "(") else { return nil }
        let task = said[..<open].trimmingCharacters(in: .whitespaces)
        let due = String(said[said.index(after: open)...].dropLast())
        guard !task.isEmpty, let day = DueDay.read(due, recordedOn: days) else { return nil }
        return (task, due, day)
    }
}

/// What adding tasks to Reminders reads of the app, each an existing member of `AppModel`.
@MainActor
protocol TaskRemindersHost: PersonalDataSource {
    var meetingMeLabel: String { get }
    var library: LibraryStore { get }
    var selectedEntryID: LibraryEntry.ID? { get }
    func libraryEntry(id: LibraryEntry.ID) -> LibraryEntry?
}

extension AppModel: TaskRemindersHost {}

/// Add to Reminders…: the action items of a transcript, the ones ticked, and the list they go to.
@MainActor
@Observable
final class TaskReminders {
    /// The list of action items the button was pressed under, where the line about the outcome shows.
    enum Place {
        case summary
        case inspector
    }

    enum Work {
        case reading
        case adding
    }

    enum Failure {
        case notAdded
        case noList
    }

    struct Ask: Identifiable {
        let id = UUID()
        let entryID: LibraryEntry.ID
        let transcript: String
        let place: Place
        var tasks: [ReminderTask]
        var access: ReminderAccess
        /// Personal data is hidden in what is written, which the sheet says before Add.
        var hides: Bool
        /// Empty until Parola may read them.
        var lists: [ReminderList] = []
        var listID: ReminderList.ID?
        var work: Work?
        var failure: Failure?

        var ticked: [ReminderTask] { tasks.filter { $0.isTicked && !$0.isAdded } }
        var list: ReminderList? { lists.first { $0.id == listID } }
        var canAdd: Bool { work == nil && access != .refused && !ticked.isEmpty }
    }

    struct Outcome: Equatable {
        let entryID: LibraryEntry.ID
        let place: Place
        let count: Int
        let list: String
        /// How much was hidden in them; nil when nothing was to be.
        var hidden: PersonalDataCount?
    }

    var ask: Ask?
    private(set) var outcome: Outcome?
    /// A test launch never reaches the real Reminders.
    @ObservationIgnored var store: any ReminderStore
    @ObservationIgnored private weak var host: (any TaskRemindersHost)?

    init(store: any ReminderStore = NoReminderStore()) {
        self.store = store
    }

    static func make(for bootstrap: AppBootstrap) -> TaskReminders {
        TaskReminders(store: reachesReminders(bootstrap) ? EventKitReminderStore() : NoReminderStore())
    }

    nonisolated static func reachesReminders(_ bootstrap: AppBootstrap) -> Bool {
        bootstrap.mode == .normal && bootstrap.sideEffects.contains(.reminders)
    }

    func connect(to host: any TaskRemindersHost) {
        precondition(self.host == nil, "task reminders connect to their host once")
        self.host = host
    }

    // MARK: - The sheet

    /// Opens the sheet; the task ends with the lists in it, when Parola may read them. It never asks for access.
    @discardableResult
    func open(_ items: [ActionItem], of entryID: LibraryEntry.ID, from place: Place) -> Task<Void, Never>? {
        guard let host, let entry = host.libraryEntry(id: entryID) else { return nil }
        let days = Self.days(of: entry)
        let tasks = items.enumerated().compactMap { index, item in
            ReminderTask(item, id: index, isMine: isMine(item.assignee, in: entry, host: host), recordedOn: days)
        }
        guard !tasks.isEmpty else { return nil }
        outcome = nil
        ask = Ask(
            entryID: entryID,
            transcript: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: host.settings.showAITitles),
            place: place, tasks: tasks, access: store.access(), hides: PersonalDataHider(host).isOn
        )
        return read()
    }

    func tick(_ id: ReminderTask.ID, _ isTicked: Bool) {
        change(id) { $0.isTicked = isTicked }
    }

    func removeDay(of id: ReminderTask.ID) {
        change(id) { $0.day = nil }
    }

    private func change(_ id: ReminderTask.ID, _ edit: (inout ReminderTask) -> Void) {
        guard var ask, let index = ask.tasks.firstIndex(where: { $0.id == id }) else { return }
        edit(&ask.tasks[index])
        self.ask = ask
    }

    /// Someone back from System Settings may have allowed what was refused.
    @discardableResult
    func checkAccessAgain() -> Task<Void, Never>? {
        guard let ask, ask.access == .refused, store.access() == .granted else { return nil }
        self.ask?.access = .granted
        return read()
    }

    private func read() -> Task<Void, Never>? {
        guard let ask, ask.work == nil, ask.access == .granted else { return nil }
        self.ask?.work = .reading
        let store = store
        return Task { [weak self, id = ask.id, entryID = ask.entryID] in
            let lists = await store.lists()
            let added = await store.tasksAdded(from: entryID)
            guard let self, self.ask?.id == id else { return }
            self.show(lists, added: added ?? [])
            self.ask?.work = nil
        }
    }

    private func show(_ lists: [ReminderList], added: Set<String>) {
        guard var ask else { return }
        ask.lists = lists
        if ask.list == nil { ask.listID = lists.first?.id }
        for index in ask.tasks.indices
        where added.contains(ask.tasks[index].text) || added.contains(ReminderLink.digest(of: ask.tasks[index].text, entry: ask.entryID)) {
            ask.tasks[index].isAdded = true
            ask.tasks[index].isTicked = false
        }
        self.ask = ask
    }

    // MARK: - Adding

    /// Writes the ticked tasks, asking for access the first time. What is in Reminders is read again right before, so a task
    /// added since the sheet opened isn't added twice. A sheet closed while macOS asks adds nothing.
    @discardableResult
    func add() -> Task<Void, Never>? {
        guard let ask, ask.canAdd else { return nil }
        self.ask?.work = .adding
        self.ask?.failure = nil
        let store = store
        return Task { [weak self, id = ask.id, entryID = ask.entryID] in
            var granted = store.access() == .granted
            if store.access() == .notDetermined { granted = await store.requestAccess() }
            guard granted else {
                self?.refused(id)
                return
            }
            let lists = await store.lists()
            let added = await store.tasksAdded(from: entryID)
            guard let self, self.ask?.id == id else { return }
            self.ask?.access = .granted
            guard let added else { return self.stop(.notAdded) }
            let chosen = self.ask?.listID
            self.show(lists, added: added)
            // The list picked is gone, and the one now shown wasn't picked.
            guard chosen == nil || chosen == self.ask?.listID else { return self.stop(.notAdded) }
            guard let ask = self.ask, let list = ask.list else { return self.stop(.noList) }
            let (reminders, hidden) = await self.reminders(of: ask)
            guard self.ask?.id == id else { return }
            guard !reminders.isEmpty else { return self.stop(nil) }
            do {
                try await store.add(reminders, to: list.id)
                self.finish(id, Outcome(entryID: entryID, place: ask.place, count: reminders.count, list: list.name, hidden: hidden))
            } catch {
                ParolaLog.error(.export, "action items could not be added to Reminders", [.error: .error(error)])
                if self.ask?.id == id { self.stop(.notAdded) }
            }
        }
    }

    private func refused(_ id: Ask.ID) {
        ParolaLog.notice(.appPermissions, "reminders access was refused")
        guard ask?.id == id else { return }
        ask?.access = .refused
        ask?.work = nil
    }

    private func stop(_ failure: Failure?) {
        ask?.failure = failure
        ask?.work = nil
    }

    private func finish(_ id: Ask.ID, _ outcome: Outcome) {
        self.outcome = outcome
        if ask?.id == id { ask = nil }
        announce(Self.line(for: outcome))
    }

    /// The ticked tasks as they are written. Reminders syncs and shares its lists, so with hiding on the titles, the transcript's name in
    /// the note and the task named in the link are hidden like any other text that leaves.
    private func reminders(of ask: Ask) async -> (reminders: [NewReminder], hidden: PersonalDataCount?) {
        let tasks = ask.ticked
        guard let host, ask.hides || PersonalDataHider(host).isOn else {
            return (tasks.compactMap { Self.reminder(for: $0, titled: $0.title, linked: $0.text, from: ask.transcript, in: ask) }, nil)
        }
        let items = tasks.map { ActionItem(assignee: $0.owner, task: $0.title) }
        let content = PersonalDataContent(
            transcript: Transcript(segments: [], language: "", modelName: "", actionItems: items), title: ask.transcript
        )
        let whole = host.selectedEntryID == ask.entryID ? host.transcript : try? await host.library.load(ask.entryID).document.transcript
        let search = await PersonalDataHider(host).search(content, within: whole.map { PersonalDataContent(transcript: $0) })
        let hidden = search.mask().hiding(content)
        let titles = hidden.transcript.actionItems?.map(\.task) ?? []
        let written = zip(tasks, titles).compactMap { task, title in
            Self.reminder(
                for: task, titled: title, linked: ReminderLink.digest(of: task.text, entry: ask.entryID), from: hidden.title ?? "", in: ask
            )
        }
        return (written, search.count())
    }

    private nonisolated static func reminder(
        for task: ReminderTask, titled title: String, linked name: String, from transcript: String, in ask: Ask
    ) -> NewReminder? {
        guard let link = ReminderLink.url(task: name, entry: ask.entryID) else { return nil }
        // Reminders doesn't show the link of a reminder another app made, so the note has one to click.
        let note = [transcript, ReminderLink.url(task: nil, entry: ask.entryID)?.absoluteString].compactMap { $0 }.joined(separator: "\n")
        return NewReminder(title: title, note: note, link: link, day: task.day.map(day))
    }

    private nonisolated static func day(_ date: Date) -> DateComponents {
        let calendar = DueDay.calendar
        var day = calendar.dateComponents([.year, .month, .day], from: date)
        // EventKit raises an exception for a date in any other calendar.
        day.calendar = calendar
        return day
    }

    /// The outcome for the place that asked, while its transcript is open.
    func outcomeLine(for entryID: LibraryEntry.ID, at place: Place) -> String? {
        outcome.flatMap { $0.entryID == entryID && $0.place == place ? Self.line(for: $0) : nil }
    }

    nonisolated static func line(for outcome: Outcome, bundle: Bundle = .main) -> String {
        let added = String(localized: "\(outcome.count) tasks added to “\(outcome.list)”", bundle: bundle)
        return outcome.hidden.map { added + ". " + PersonalDataText.hiddenWithCaution($0, bundle: bundle) } ?? added
    }

    nonisolated static func accessOffMessage(bundle: Bundle = .main) -> String {
        String(localized: "Parola can't use Reminders. Allow it in System Settings → Privacy & Security → Reminders.", bundle: bundle)
    }

    // MARK: - Whose and when

    /// Yours by the speaker's person, by your name, or by your first name when no other speaker here has it.
    private func isMine(_ owner: String?, in entry: LibraryEntry, host: any TaskRemindersHost) -> Bool {
        guard let owner else { return false }
        let people = host.peopleController
        if let id = entry.speakerAssignments[owner] { return people.person(id: id)?.isMe == true }
        let name = Person.normalizedName(owner)
        let me = Person.normalizedName(host.meetingMeLabel)
        if name == me { return true }
        let first = { (name: String) -> String? in name.split(separator: " ").first.map(String.init) }
        guard name == first(me) else { return false }
        return !people.transcriptSpeakers.map(Person.normalizedName).contains { $0 != me && first($0) == name }
    }

    /// The days the recording covers. None for a file, a link or a recovered recording, whose entry was made at another time.
    private nonisolated static func days(of entry: LibraryEntry) -> [Date] {
        guard entry.manifest.source == .microphone || entry.manifest.source == .systemAudio,
              entry.manifest.title?.hasSuffix(String(localized: "(recovered)")) != true else { return [] }
        let recorded = CalendarEventRules.recorded(entry)
        return [recorded.start, recorded.end]
    }
}
