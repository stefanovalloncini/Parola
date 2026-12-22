import ParolaCore
import SwiftUI
import WidgetKit

@main
struct ParolaWidgetBundle: WidgetBundle {
    var body: some Widget {
        LastTranscriptWidget()
        RecordWidget()
        TodayWidget()
    }
}

struct LastTranscriptWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "app.parola.widget.last-transcript", provider: DesktopWidgetProvider()) { entry in
            LastTranscriptWidgetView(entry: entry)
        }
        .configurationDisplayName("Last Transcript")
        .description("Your newest transcript. Click it to open it.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct RecordWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "app.parola.widget.record", provider: DesktopWidgetProvider(rechecksTake: true)) { entry in
            RecordWidgetView(entry: entry)
        }
        .configurationDisplayName("Record")
        .description("Start a recording in Parola.")
        .supportedFamilies([.systemSmall])
    }
}

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "app.parola.widget.today", provider: DesktopWidgetProvider()) { entry in
            TodayWidgetView(entry: entry)
        }
        .configurationDisplayName("Today")
        .description("The words you dictated and the audio you transcribed today.")
        .supportedFamilies([.systemSmall])
    }
}

struct LastTranscriptWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: DesktopWidgetEntry

    var body: some View {
        LastTranscriptContent(snapshot: entry.snapshot, isMedium: family == .systemMedium, isFullColor: renderingMode == .fullColor)
            .widgetURL(LastTranscriptContent.link(for: entry.snapshot))
            .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct RecordWidgetView: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: DesktopWidgetEntry

    var body: some View {
        RecordContent(snapshot: entry.snapshot, isFullColor: renderingMode == .fullColor)
            .widgetURL(RecordContent.link(for: entry.snapshot))
            .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct TodayWidgetView: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: DesktopWidgetEntry

    var body: some View {
        TodayContent(snapshot: entry.snapshot, isFullColor: renderingMode == .fullColor)
            .widgetURL(DesktopWidgetLink.app(scheme: AppVariant.current.urlScheme))
            .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct DesktopWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: DesktopWidgetSnapshot?

    init(date: Date, snapshot: DesktopWidgetSnapshot?) {
        self.date = date
        self.snapshot = snapshot
    }

    init(_ entry: DesktopWidgetTimeline.Entry) {
        self.init(date: entry.date, snapshot: entry.snapshot)
    }
}

struct DesktopWidgetProvider: TimelineProvider {
    var rechecksTake = false

    func placeholder(in context: Context) -> DesktopWidgetEntry {
        DesktopWidgetEntry(date: Date(), snapshot: .sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (DesktopWidgetEntry) -> Void) {
        guard !context.isPreview else {
            completion(DesktopWidgetEntry(date: Date(), snapshot: .sample))
            return
        }
        let plan = DesktopWidgetTimeline.plan(for: DesktopWidgetStore.read(from: DesktopWidgetStore.containerURL), now: Date())
        completion(DesktopWidgetEntry(date: plan.entries[0].date, snapshot: plan.entries[0].snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DesktopWidgetEntry>) -> Void) {
        let plan = DesktopWidgetTimeline.plan(
            for: DesktopWidgetStore.read(from: DesktopWidgetStore.containerURL), now: Date(), rechecksTake: rechecksTake
        )
        let policy: TimelineReloadPolicy = plan.reloadAt.map { .after($0) } ?? .never
        completion(Timeline(entries: plan.entries.map(DesktopWidgetEntry.init), policy: policy))
    }
}

extension DesktopWidgetSnapshot {
    /// What the widget gallery shows before a widget is placed.
    static var sample: DesktopWidgetSnapshot {
        let now = Date()
        return DesktopWidgetSnapshot(
            latest: Latest(
                id: "sample",
                title: String(localized: "Team standup"),
                firstLine: String(localized: "Release moved to Thursday."),
                date: now.addingTimeInterval(-3_600),
                durationSeconds: 900
            ),
            today: Today(wordsDictated: 1_240, minutesTranscribed: 38, end: .distantFuture),
            take: nil,
            canRecord: true
        )
    }
}
