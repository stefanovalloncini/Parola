import ParolaCore
import SwiftUI
import WidgetKit

@main
struct ParolaWidgetBundle: WidgetBundle {
    var body: some Widget {
        ParolaQuickActionsWidget()
        RecordingLiveActivity()
        RecordControl()
        #if PAROLA_KEYBOARD
        DictateControl()
        #endif
        ParolaWeekWidget()
        ParolaLiveCaptionsControl()
        ParolaOpenLastControl()
    }
}

struct ParolaQuickActionsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.parola.QuickActions", provider: ParolaTimelineProvider()) { entry in
            ParolaWidgetView(entry: entry)
                .tint(Color("AccentColor"))
        }
        .configurationDisplayName("Parola")
        .description("Record and see your latest transcripts.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular])
    }
}

struct ParolaWeekWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.parola.Week", provider: ParolaTimelineProvider()) { entry in
            ParolaWeekView(entry: entry)
                .tint(Color("AccentColor"))
        }
        .configurationDisplayName("This week")
        .description("The words and minutes you transcribed this week.")
        .supportedFamilies([.systemSmall])
    }
}

struct ParolaWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let recording: WidgetRecordingMode
}

struct ParolaTimelineProvider: TimelineProvider {
    private static let unreadableRetry: TimeInterval = 15 * 60

    func placeholder(in context: Context) -> ParolaWidgetEntry {
        ParolaWidgetEntry(date: Date(), snapshot: .placeholder, recording: .idle)
    }

    func getSnapshot(in context: Context, completion: @escaping (ParolaWidgetEntry) -> Void) {
        let now = Date()
        let snapshot = context.isPreview ? WidgetSnapshot.placeholder : (WidgetSnapshotStore.read() ?? .empty)
        completion(entry(snapshot, at: now, recording: context.isPreview ? .idle : currentRecording()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ParolaWidgetEntry>) -> Void) {
        let now = Date()
        let recording = currentRecording()
        guard let stored = WidgetSnapshotStore.read() else {
            let unreadable = WidgetSnapshotStore.exists()
            let policy: TimelineReloadPolicy = unreadable ? .after(now.addingTimeInterval(Self.unreadableRetry)) : .never
            completion(Timeline(entries: [entry(.empty, at: now, recording: recording)], policy: policy))
            return
        }
        var entries = [entry(stored, at: now, recording: recording)]
        var policy = TimelineReloadPolicy.never
        let runningUntil = RecordingShared.runningUntil ?? .distantFuture
        if recording != .idle, runningUntil != .distantFuture { entries.append(entry(stored, at: runningUntil, recording: .idle)) }
        if let boundary = Calendar.current.dateInterval(of: .weekOfYear, for: now)?.end {
            entries.append(entry(stored, at: boundary, recording: boundary < runningUntil ? recording : .idle))
            entries.sort { $0.date < $1.date }
            policy = .after(boundary)
        }
        completion(Timeline(entries: entries, policy: policy))
    }

    private func currentRecording() -> WidgetRecordingMode {
        WidgetRecordingMode(RecordingShared.snapshot)
    }

    private func entry(_ snapshot: WidgetSnapshot, at date: Date, recording: WidgetRecordingMode) -> ParolaWidgetEntry {
        ParolaWidgetEntry(date: date, snapshot: snapshot.resolved(at: date), recording: recording)
    }
}

extension WidgetSnapshot {
    static let placeholder = WidgetSnapshot(
        recents: [
            Recent(
                id: "placeholder-1",
                title: String(localized: "Team standup"),
                date: Date(),
                durationSeconds: 900,
                summary: String(localized: "Release moved to Thursday.")
            ),
            Recent(id: "placeholder-2", title: String(localized: "Voice memo"), date: Date().addingTimeInterval(-86_400), durationSeconds: 120, summary: nil),
            Recent(id: "placeholder-3", title: String(localized: "Interview notes"), date: Date().addingTimeInterval(-172_800), durationSeconds: 2_400, summary: nil)
        ],
        week: Week(words: 4_200, minutes: 38, start: .distantPast, end: .distantFuture),
        liveCaptionsOn: false
    )
}
