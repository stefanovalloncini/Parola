import CryptoKit
import EventKit
import Foundation
import ParolaCore

/// Whether Parola may use Reminders.
enum ReminderAccess: Equatable, Sendable {
    case granted
    case notDetermined
    case refused
}

/// A list a reminder can go to.
struct ReminderList: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

/// A reminder to write. A day makes it due on that day, at no hour.
struct NewReminder: Equatable, Sendable {
    var title: String
    var note: String
    var link: URL
    var day: DateComponents?
}

/// The link a reminder carries: it opens the transcript, and names the task so the reminder is found again after someone rewords it.
enum ReminderLink {
    private static let entryName = "entry"
    private static let taskName = "task"

    /// Without a task it only opens the transcript, short enough to read in a note.
    static func url(task: String?, entry: LibraryEntry.ID, scheme: String = AppVariant.current.urlScheme) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "open"
        components.queryItems = [URLQueryItem(name: entryName, value: entry)]
        if let task { components.queryItems?.append(URLQueryItem(name: taskName, value: task)) }
        return components.url
    }

    /// What names a task whose words are hidden: the same every time, so its reminder is still found again.
    static func digest(of task: String, entry: LibraryEntry.ID) -> String {
        SHA256.hash(data: Data("\(entry)\n\(task)".utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// The task `url` names, when it is a link Parola made for that entry.
    static func task(in url: URL, of entry: LibraryEntry.ID, scheme: String = AppVariant.current.urlScheme) -> String? {
        guard url.scheme?.lowercased() == scheme,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.first(where: { $0.name == entryName })?.value == entry else { return nil }
        return items.first { $0.name == taskName }?.value
    }
}

/// Apple Reminders as Parola uses it: it adds, and reads back only the links of the reminders it added.
protocol ReminderStore: Sendable {
    func access() -> ReminderAccess
    func requestAccess() async -> Bool
    /// The lists that take a reminder, the default one first.
    func lists() async -> [ReminderList]
    /// The tasks of an entry that are in Reminders already, done or not; nil when they can't be read.
    func tasksAdded(from entry: LibraryEntry.ID) async -> Set<String>?
    /// Writes all of them or none.
    func add(_ reminders: [NewReminder], to list: ReminderList.ID) async throws
}

enum ReminderStoreError: Error {
    case unavailable
    case listGone
}

/// A launch that must never reach Reminders, as tests and the sandbox are.
struct NoReminderStore: ReminderStore {
    func access() -> ReminderAccess { .refused }
    func requestAccess() async -> Bool { false }
    func lists() async -> [ReminderList] { [] }
    func tasksAdded(from entry: LibraryEntry.ID) async -> Set<String>? { nil }
    func add(_ reminders: [NewReminder], to list: ReminderList.ID) async throws { throw ReminderStoreError.unavailable }
}

/// Reminders through EventKit, which gives full access or none.
struct EventKitReminderStore: ReminderStore {
    func access() -> ReminderAccess {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: .granted
        case .notDetermined: .notDetermined
        default: .refused
        }
    }

    func requestAccess() async -> Bool {
        (try? await EKEventStore().requestFullAccessToReminders()) ?? false
    }

    func lists() async -> [ReminderList] {
        await RemindersDatabase.shared.lists()
    }

    func tasksAdded(from entry: LibraryEntry.ID) async -> Set<String>? {
        await RemindersDatabase.shared.tasksAdded(from: entry)
    }

    func add(_ reminders: [NewReminder], to list: ReminderList.ID) async throws {
        try await RemindersDatabase.shared.add(reminders, to: list)
    }
}

/// The EventKit store reminders go through. It is made once access is granted: one made before holds no lists.
private actor RemindersDatabase {
    static let shared = RemindersDatabase()

    private lazy var store = EKEventStore()

    func lists() -> [ReminderList] {
        let first = store.defaultCalendarForNewReminders()?.calendarIdentifier
        let writable = store.calendars(for: .reminder).filter { $0.allowsContentModifications }
        let ordered = writable.filter { $0.calendarIdentifier == first } + writable.filter { $0.calendarIdentifier != first }
        let namesakes = Dictionary(grouping: writable) { $0.title }.mapValues(\.count)
        return ordered.map { list in
            let account = list.source?.title ?? ""
            let hasNamesake = (namesakes[list.title] ?? 0) > 1 && !account.isEmpty
            return ReminderList(id: list.calendarIdentifier, name: hasNamesake ? "\(list.title) (\(account))" : list.title)
        }
    }

    func tasksAdded(from entry: LibraryEntry.ID) async -> Set<String>? {
        let everything = store.predicateForReminders(in: nil)
        return await withCheckedContinuation { continuation in
            // EventKit answers on a queue of its own, where a closure isolated to this actor would trap.
            store.fetchReminders(matching: everything) { @Sendable found in
                continuation.resume(returning: found.map { reminders in
                    Set(reminders.compactMap { reminder in reminder.url.flatMap { ReminderLink.task(in: $0, of: entry) } })
                })
            }
        }
    }

    func add(_ reminders: [NewReminder], to listID: ReminderList.ID) throws {
        guard let list = store.calendar(withIdentifier: listID) else { throw ReminderStoreError.listGone }
        do {
            for new in reminders {
                let reminder = EKReminder(eventStore: store)
                reminder.calendar = list
                reminder.title = new.title
                reminder.notes = new.note
                reminder.url = new.link
                reminder.dueDateComponents = new.day
                try store.save(reminder, commit: false)
            }
            try store.commit()
        } catch {
            store.reset()
            throw error
        }
    }
}
