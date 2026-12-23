import SwiftUI
import ParolaCore

/// The events around a recording, the nearest one marked.
struct CalendarEventSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var linker = model.calendarMeetings.eventLinker
        SheetFrame(
            title: "Link to Calendar Event",
            onClose: { linker.ask = nil },
            content: { content(linker) },
            footer: { footer(linker) }
        )
        .sheetDescription(
            linker.ask?.takesGuests == true
                ? Text("The transcript takes the event's title, and its guests are offered as names for the speakers.")
                : Text("The transcript takes the event's title.")
        )
        .sheetSize(width: 480, minHeight: 200, maxHeight: 460)
        .footerHasCancel()
        .axBranch("CalendarEvent")
    }

    @ViewBuilder
    private func content(_ linker: CalendarEventLinker) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.regular) {
                switch linker.ask?.events {
                case .read(let events) where events.isEmpty:
                    note(
                        linker.ask?.wasAdded == true
                            ? Text("No events around the time this was added.") : Text("No events around the time this was recorded.")
                    )
                case .read(let events):
                    picker(events, linker)
                    if let ask = linker.ask, ask.keepsTitle {
                        Toggle("Replace the title “\(ask.title)”", isOn: Binding(
                            get: { linker.ask?.replacesTitle ?? false },
                            set: { linker.ask?.replacesTitle = $0 }
                        ))
                        .axLeaf("Toggle.ReplaceTitle")
                    }
                case .refused:
                    note(Text(verbatim: AppModel.calendarAccessOffMessage()))
                case .reading, nil:
                    HStack(spacing: DS.Spacing.small) {
                        ProgressView().controlSize(.small)
                        note(Text("Reading your calendar…"))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.Spacing.regular)
        }
    }

    private func picker(_ events: [MeetingCalendarEvent], _ linker: CalendarEventLinker) -> some View {
        Picker("Event", selection: Binding(get: { linker.ask?.chosenID }, set: { linker.ask?.chosenID = $0 })) {
            ForEach(events, id: \.id) { event in
                VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                    Text(verbatim: UpcomingMeetingRules.title(of: event) ?? "")
                        .foregroundStyle(DS.Color.primaryText)
                        .lineLimit(1)
                    Text(verbatim: Self.details(of: event))
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .lineLimit(1)
                }
                .padding(.vertical, DS.Spacing.hair)
                .tag(String?.some(event.id))
            }
        }
        .pickerStyle(.radioGroup)
        .labelsHidden()
        .axLeaf("Picker.Event")
    }

    private func note(_ text: Text) -> some View {
        text
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .axLeaf("Text.Note")
    }

    private func footer(_ linker: CalendarEventLinker) -> some View {
        HStack(spacing: DS.Spacing.small) {
            Spacer(minLength: DS.Spacing.small)
            Button("Cancel") { linker.ask = nil }
                .sheetSecondaryAction()
                .keyboardShortcut(.cancelAction)
                .axLeaf("Button.Cancel")
            Button("Link Event") { linker.link() }
                .sheetPrimaryAction()
                .keyboardShortcut(.defaultAction)
                .disabled(linker.ask?.canLink != true)
                .axLeaf("Button.Link")
        }
    }

    /// "22 Dec 2026, 10:00 – 10:30 · Ana and Marco"
    static func details(of event: MeetingCalendarEvent, locale: Locale = AppFormat.locale) -> String {
        let when = (event.start..<max(event.start, event.end)).formatted(Date.IntervalFormatStyle(date: .abbreviated, time: .shortened, locale: locale))
        let guests = MeetingCalendarGuests.candidates(of: event).map(\.name)
        guard !guests.isEmpty else { return when }
        return when + " · " + guests.formatted(.list(type: .and).locale(locale))
    }
}
