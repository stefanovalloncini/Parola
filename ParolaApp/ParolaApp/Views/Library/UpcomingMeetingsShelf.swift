import SwiftUI
import ParolaCore

enum UpcomingMeetingCopy {
    /// "10:00 – 10:30" today, "Tomorrow, 9:00 – 9:30" for tomorrow's first.
    static func when(
        _ meeting: UpcomingMeeting, now: Date = Date(), calendar: Calendar = .current, bundle: Bundle = .main, locale: Locale = AppFormat.locale
    ) -> String {
        let times = (meeting.start..<meeting.end).formatted(Date.IntervalFormatStyle(date: .omitted, time: .shortened, locale: locale))
        guard !calendar.isDate(meeting.start, inSameDayAs: now) else { return times }
        return String(localized: "Tomorrow, \(times)", bundle: bundle)
    }
}

/// Home's next meetings from the calendar, as cards in the folder shelf's columns: the time, the title, which opens the event's details, and Record once the meeting is near.
struct UpcomingMeetingsShelf: View {
    @Environment(AppModel.self) private var model
    @State private var columns = 1

    var body: some View {
        let meetings = model.calendarMeetings.upcoming
        if !meetings.isEmpty {
            VStack(alignment: .leading, spacing: DS.Spacing.small) {
                SectionCaption("Upcoming Meetings")
                    .padding(.top, DS.Spacing.large)
                    .accessibilityHidden(true)
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: DS.Spacing.regular), count: columns),
                    alignment: .leading,
                    spacing: DS.Spacing.regular
                ) {
                    ForEach(Array(meetings.enumerated()), id: \.element.id) { index, meeting in
                        UpcomingMeetingCard(meeting: meeting)
                            .axBranch("Meeting\(index + 1)")
                    }
                }
                .onGeometryChange(for: Int.self) { FolderShelfRules.columnCount(width: $0.size.width) } action: { columns = $0 }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Upcoming Meetings")
            .axBranch("UpcomingMeetings")
        }
    }
}

private struct UpcomingMeetingCard: View {
    let meeting: UpcomingMeeting
    @Environment(AppModel.self) private var model
    @State private var showsDetails = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.regular, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            TimelineView(.everyMinute) { context in
                Text(verbatim: UpcomingMeetingCopy.when(meeting, now: context.date))
                    .font(DS.Font.secondaryDigits)
                    .foregroundStyle(DS.Color.secondaryText)
                    .lineLimit(1)
            }
            Button { showsDetails = true } label: {
                Text(verbatim: meeting.title)
                    .font(DS.Font.heading)
                    .foregroundStyle(DS.Color.primaryText)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(QuietButtonStyle(reach: CGSize(width: 5, height: 1)))
            .padding(.top, DS.Spacing.hair)
            .popover(isPresented: $showsDetails, arrowEdge: .bottom) {
                UpcomingMeetingDetails(meeting: meeting)
            }
            .help("Show the event's details")
            .accessibilityHint("Shows the event's details")
            .axLeaf("Button.Details")
            TimelineView(.everyMinute) { context in
                if UpcomingMeetingRules.canRecord(meeting, at: context.date) {
                    recordControls
                        .disabled(model.recordingActive)
                        .padding(.top, DS.Spacing.small)
                }
            }
        }
        .padding(DS.Spacing.regular)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            shape
                .fill(DS.Palette.surface)
                .shadow(color: DS.Elevation.card.color, radius: DS.Elevation.card.radius, y: DS.Elevation.card.y)
        }
        .overlay { shape.strokeBorder(DS.Palette.divider, lineWidth: 1) }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var recordControls: some View {
        let meetings = model.calendarMeetings
        if meetings.joining?.meeting.id == meeting.id {
            VStack(alignment: .leading, spacing: DS.Spacing.tight) {
                HStack(spacing: DS.Spacing.tight) {
                    Text("Waiting for the call…")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Button { meetings.stopJoining() } label: {
                        Image(systemName: "xmark")
                            .font(DS.Font.caption)
                    }
                    .buttonStyle(GlyphButtonStyle(side: 20))
                    .foregroundStyle(DS.Color.secondaryText)
                    .help("Stop waiting for the call")
                    .accessibilityLabel("Cancel")
                    .axLeaf("Button.CancelJoin")
                }
                recordButton
            }
        } else if meetings.canJoin(meeting) {
            Button {
                meetings.join(meeting)
                if meetings.joining != nil { announce(String(localized: "Waiting for the call…")) }
            } label: {
                ViewThatFits(in: .horizontal) {
                    Label("Join & Record", systemImage: "record.circle")
                    Text("Join & Record")
                        .minimumScaleFactor(0.85)
                }
                .lineLimit(1)
            }
            .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
            .help("Open the call's link and start recording when the call starts")
            .accessibilityLabel(Text("Join and record \(meeting.title)"))
            .axLeaf("Button.JoinAndRecord")
        } else {
            recordButton
        }
    }

    private var recordButton: some View {
        Button { model.calendarMeetings.record(meeting) } label: {
            Label("Record", systemImage: "record.circle")
        }
        .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
        .help("Start recording now")
        .accessibilityLabel(Text("Record \(meeting.title)"))
        .axLeaf("Button.Record")
    }
}

/// The event as the calendar has it: when, who is invited and the call's link.
private struct UpcomingMeetingDetails: View {
    let meeting: UpcomingMeeting

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            Text(verbatim: meeting.title)
                .font(DS.Font.heading)
                .foregroundStyle(DS.Color.primaryText)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: UpcomingMeetingCopy.when(meeting))
                .font(DS.Font.secondaryDigits)
                .foregroundStyle(DS.Color.secondaryText)
            if !meeting.guests.isEmpty {
                SectionCaption("Guests", level: .nested)
                    .padding(.top, DS.Spacing.tight)
                Text(verbatim: meeting.guests.map(\.name).formatted(.list(type: .and)))
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let link = meeting.link {
                Link(destination: link) {
                    Label {
                        Text(verbatim: link.host() ?? link.absoluteString)
                    } icon: {
                        Image(systemName: "video")
                    }
                }
                .font(DS.Font.secondary)
                .padding(.top, DS.Spacing.tight)
                .axLeaf("Link.Call")
            }
        }
        .padding(DS.Spacing.regular)
        .frame(width: 280, alignment: .leading)
        .axBranch("UpcomingMeetingDetails")
    }
}
