import Foundation
import ParolaCore

enum CalendarEventRules {
    /// How far on each side of a recording its event is looked for.
    nonisolated static let reach: TimeInterval = 12 * 3600
    nonisolated static let shown = 6

    /// When the entry was recorded: an entry is made as its recording ends.
    nonisolated static func recorded(_ entry: LibraryEntry) -> DateInterval {
        let length = max(0, entry.durationSeconds ?? 0)
        return DateInterval(start: entry.createdAt.addingTimeInterval(-length), duration: length)
    }

    /// The events a recording may be of, the nearest first: those it overlaps, then by how far off they are.
    nonisolated static func nearest(_ events: [MeetingCalendarEvent], to recorded: DateInterval) -> [MeetingCalendarEvent] {
        let gap = { (event: MeetingCalendarEvent) in
            max(0, event.start.timeIntervalSince(recorded.end), recorded.start.timeIntervalSince(event.end))
        }
        let offset = { (event: MeetingCalendarEvent) in abs(event.start.timeIntervalSince(recorded.start)) }
        let candidates = events.filter { event in
            !event.isAllDay && !event.declined && !event.isCancelled && !event.isSomeoneElses && UpcomingMeetingRules.title(of: event) != nil
        }
        return Array(candidates.sorted { (gap($0), offset($0)) < (gap($1), offset($1)) }.prefix(shown))
    }

    /// Whether Parola made the entry's name up. A file's own name and any name with a source count as someone's.
    nonisolated static func nameIsMadeUp(_ entry: LibraryEntry, bundle: Bundle = .main) -> Bool {
        guard entry.manifest.titleSource == nil else { return false }
        let stored = entry.manifest.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !stored.isEmpty else { return entry.manifest.source != .file || LibraryEntryDisplay.isPlaceholderName(entry.title) }
        let name = TakeTitleState.split(stored, bundle: bundle).name
        if LibraryEntryDisplay.isPlaceholderName(name) { return true }
        // A bundle from before titles kept their source may hold a typed one, so only a name with a date and a time in it counts.
        guard name.count(where: \.isNumber) >= 4 else { return false }
        let mark = "\u{1}"
        let stamps = [
            String(localized: "Meeting \(mark)", bundle: bundle), String(localized: "Recording \(mark)", bundle: bundle),
            String(localized: "Web video — \(mark)", bundle: bundle), "Meeting \(mark)", "Recording \(mark)", "Web video — \(mark)",
        ]
        return stamps.contains { stamp in
            let parts = stamp.components(separatedBy: mark)
            return parts.count == 2 && !(parts[0] + parts[1]).isEmpty && name.hasPrefix(parts[0]) && name.hasSuffix(parts[1])
        }
    }
}

/// What linking a transcript to an event uses of the app.
@MainActor
protocol CalendarEventLinkerHost: AnyObject {
    var library: LibraryStore { get }
    func libraryEntry(id: LibraryEntry.ID) -> LibraryEntry?
    func refreshLibrary()
    func registerUndoStep(actionName: String, target: AnyObject?, _ revert: @escaping @MainActor @Sendable (AppModel) -> Void)
    func noteLibraryFailure(_ action: String, _ error: Error)
}

extension AppModel: CalendarEventLinkerHost {}

/// Link to Calendar Event…: the events around a recording, and the one chosen giving it its title and its guests as names for the speakers.
@MainActor
@Observable
final class CalendarEventLinker {
    /// The sheet: the events once they are read, and the one marked.
    struct Ask: Identifiable, Equatable {
        enum Events: Equatable {
            case reading
            case refused
            case read([MeetingCalendarEvent])
        }

        let id = UUID()
        let entryID: LibraryEntry.ID
        let title: String
        /// The entry goes by a name Parola didn't make up, so the event's title replaces it only if asked to.
        let keepsTitle: Bool
        var events: Events = .reading
        var chosenID: String?
        var replacesTitle = false

        var chosen: MeetingCalendarEvent? {
            guard case .read(let events) = events else { return nil }
            return events.first { $0.id == chosenID }
        }
    }

    private struct Naming: Equatable, Sendable {
        var title: String?
        var source: TitleSource?
        var guests: [SpeakerCandidate]
    }

    var ask: Ask?
    @ObservationIgnored private var writes: Task<Void, Never>?
    @ObservationIgnored private weak var host: (any CalendarEventLinkerHost)?

    func connect(to host: any CalendarEventLinkerHost) {
        self.host = host
    }

    /// Opens the sheet and reads the events around the recording; the task ends with them in it.
    @discardableResult
    func open(for entryID: LibraryEntry.ID, shownTitle: String, calendar: any MeetingCalendar) -> Task<Void, Never>? {
        guard let entry = host?.libraryEntry(id: entryID) else { return nil }
        var opened = Ask(entryID: entryID, title: shownTitle, keepsTitle: !CalendarEventRules.nameIsMadeUp(entry))
        guard calendar.access() == .granted else {
            opened.events = .refused
            ask = opened
            return nil
        }
        ask = opened
        let recorded = CalendarEventRules.recorded(entry)
        return Task { [weak self, id = opened.id] in
            let events = await calendar.events(
                from: recorded.start.addingTimeInterval(-CalendarEventRules.reach), to: recorded.end.addingTimeInterval(CalendarEventRules.reach)
            )
            guard let self, self.ask?.id == id else { return }
            let nearest = CalendarEventRules.nearest(events, to: recorded)
            self.ask?.events = .read(nearest)
            self.ask?.chosenID = nearest.first?.id
        }
    }

    /// Gives the entry the marked event's guests, and its title unless the entry has a name of its own that stays.
    @discardableResult
    func link() -> Task<Void, Never>? {
        guard let host, let ask, let event = ask.chosen else { return nil }
        self.ask = nil
        guard let entry = host.libraryEntry(id: ask.entryID) else { return nil }
        let old = Naming(title: entry.manifest.title, source: entry.manifest.titleSource, guests: entry.speakerCandidates)
        var new = old
        new.guests = MeetingCalendarGuests.candidates(of: event)
        if ask.replacesTitle || CalendarEventRules.nameIsMadeUp(entry), let title = UpcomingMeetingRules.title(of: event) {
            new.title = title
            new.source = .source
        }
        guard new != old else { return nil }
        return apply(new, replacing: old, to: entry.id)
    }

    @discardableResult
    private func apply(_ new: Naming, replacing old: Naming, to id: LibraryEntry.ID) -> Task<Void, Never>? {
        guard let host else { return nil }
        host.registerUndoStep(actionName: String(localized: "Link to Calendar Event"), target: nil) {
            $0.calendarMeetings.eventLinker.apply(old, replacing: new, to: id)
        }
        let previous = writes
        let library = host.library
        let task = Task { [weak self] in
            await previous?.value
            do {
                if new.title != old.title || new.source != old.source {
                    try await library.restoreTitle(new.title, source: new.source, for: id)
                }
                if new.guests != old.guests { try await library.setSpeakerCandidates(new.guests, for: id) }
            } catch {
                self?.host?.noteLibraryFailure(String(localized: "Couldn't link the event"), error)
            }
            self?.host?.refreshLibrary()
        }
        writes = task
        return task
    }
}
