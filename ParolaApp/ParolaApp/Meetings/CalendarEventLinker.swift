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
        // A bundle from before titles kept their source may hold a typed one, so a stamp must read back as the date and time Parola writes.
        return LibraryEntryDisplay.isPlaceholderName(name) || stamps(bundle: bundle).contains { before, after in
            name.hasPrefix(before) && name.hasSuffix(after) && isDateAndTime(String(name.dropFirst(before.count).dropLast(after.count)))
        }
    }

    /// What stands around the date in a take's generated name, in the app's language and in English.
    private nonisolated static func stamps(bundle: Bundle) -> [(before: String, after: String)] {
        let mark = "\u{1}"
        let names = [
            String(localized: "Meeting \(mark)", bundle: bundle), String(localized: "Recording \(mark)", bundle: bundle),
            "Meeting \(mark)", "Recording \(mark)",
        ]
        return names.compactMap { name in
            let parts = name.components(separatedBy: mark)
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
    }

    /// Whether a text is exactly what `AppFormat.dateAndTime` writes for some moment, in the Mac's language now or another of the app's.
    private nonisolated static func isDateAndTime(_ text: String) -> Bool {
        let region = AppFormat.locale.region?.identifier
        let locales = [AppFormat.locale] + ["en", "it", "es", "fr", "de"].map { language in
            Locale(identifier: region.map { "\(language)_\($0)" } ?? language)
        }
        return locales.contains { locale in
            let style = Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale)
            guard let date = try? Date(text, strategy: style.parseStrategy) else { return false }
            return AppFormat.dateAndTime(date, locale: locale) == text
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

extension AppModel: CalendarEventLinkerHost {
    /// Read by the menus, so it asks the open entry's link and not the entry, which would redraw them on every library write.
    var offersEventForOpenEntry: Bool { calendarMeetings.readsCalendar && selectedEntrySourceLink == nil }

    func askForEventOfOpenEntry() {
        guard let entry = selectedEntryID.flatMap(libraryEntry(id:)) else { return }
        calendarMeetings.askForEvent(of: entry)
    }
}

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
        /// Speaker names from the calendar are on, so the event's guests come with it; off, none is kept from what is read.
        let takesGuests: Bool
        /// An imported file, whose recording Parola wasn't there for: its events are the ones around the time it was added.
        let wasAdded: Bool
        var events: Events = .reading
        var chosenID: String?
        var replacesTitle = false

        var chosen: MeetingCalendarEvent? {
            guard case .read(let events) = events else { return nil }
            return events.first { $0.id == chosenID }
        }

        /// Off while the marked event would leave the entry as it is.
        var canLink: Bool {
            guard let chosen else { return false }
            return !keepsTitle || replacesTitle || !MeetingCalendarGuests.candidates(of: chosen).isEmpty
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
    func open(for entryID: LibraryEntry.ID, shownTitle: String, takesGuests: Bool, calendar: any MeetingCalendar) -> Task<Void, Never>? {
        guard let entry = host?.libraryEntry(id: entryID) else { return nil }
        var opened = Ask(
            entryID: entryID, title: shownTitle, keepsTitle: !CalendarEventRules.nameIsMadeUp(entry), takesGuests: takesGuests,
            wasAdded: entry.manifest.source == .file
        )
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
            var nearest = CalendarEventRules.nearest(events, to: recorded)
            if !takesGuests { for index in nearest.indices { nearest[index].attendees = [] } }
            self.ask?.events = .read(nearest)
            self.ask?.chosenID = nearest.first?.id
        }
    }

    /// Gives the entry the marked event's title, unless it has a name of its own that stays, and its guests when those are asked for.
    /// An event without guests leaves the ones the entry has.
    @discardableResult
    func link() -> Task<Void, Never>? {
        guard let host, let ask, ask.canLink, let event = ask.chosen else { return nil }
        self.ask = nil
        guard let entry = host.libraryEntry(id: ask.entryID) else { return nil }
        let old = Naming(title: entry.manifest.title, source: entry.manifest.titleSource, guests: entry.speakerCandidates)
        var new = old
        let guests = MeetingCalendarGuests.candidates(of: event)
        if !guests.isEmpty { new.guests = guests }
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
