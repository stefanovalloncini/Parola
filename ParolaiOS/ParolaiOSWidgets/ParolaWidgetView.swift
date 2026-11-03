import AppIntents
import ParolaCore
import SwiftUI
import WidgetKit

struct ParolaWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ParolaWidgetEntry

    private var snapshot: WidgetSnapshot { entry.snapshot }

    var body: some View {
        content
            .widgetURL(family == .accessoryCircular || entry.recording != .idle ? nil : snapshot.recents.first.map { ParolaWidgetLink.open($0.id) })
            .containerBackground(.fill.tertiary, for: .widget)
    }

    @ViewBuilder
    private var content: some View {
        if entry.recording != .idle {
            ParolaRecordingView(mode: entry.recording)
        } else {
            idleContent
        }
    }

    @ViewBuilder
    private var idleContent: some View {
        switch family {
        case .accessoryCircular:
            circular
        case .accessoryRectangular:
            rectangular
        case .systemLarge:
            large
        case .systemMedium:
            medium
        default:
            small
        }
    }

    // MARK: - Lock Screen

    private var circular: some View {
        Button(intent: StartRecordingIntent()) {
            ZStack {
                AccessoryWidgetBackground()
                Label("Record", systemImage: "mic.fill").labelStyle(.iconOnly).widgetAccentable()
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var rectangular: some View {
        if let latest = snapshot.recents.first {
            VStack(alignment: .leading, spacing: 2) {
                Text(latest.title).font(.headline).lineLimit(2).privacySensitive().widgetAccentable()
                lengthCaption(latest, font: .caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text("No transcripts yet").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Home Screen

    private var small: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "waveform").font(.title2).foregroundStyle(.tint).widgetAccentable()
            Spacer(minLength: 0)
            latestLabel(lines: 2)
            recordButton
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var medium: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: "waveform").font(.title2).foregroundStyle(.tint).widgetAccentable()
                Spacer(minLength: 0)
                latestLabel(lines: 2)
            }
            Spacer(minLength: 0)
            VStack(spacing: 6) {
                recordButton
                Button(intent: OpenLastTranscriptIntent()) {
                    Label("Open Last", systemImage: "doc.text").font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Parola", systemImage: "waveform").font(.headline).widgetAccentable()
                Spacer()
                recordButton
            }
            if snapshot.recents.isEmpty {
                Spacer()
                Text("No transcripts yet").font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                Spacer()
            } else {
                ForEach(snapshot.recents) { recent in
                    Link(destination: ParolaWidgetLink.open(recent.id)) { row(recent) }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func row(_ recent: WidgetSnapshot.Recent) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(recent.title).font(.subheadline.weight(.semibold)).lineLimit(1).privacySensitive()
            Text(ParolaWidgetFormat.detail(date: recent.date, seconds: recent.durationSeconds))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let summary = recent.summary {
                Text(summary).font(.caption).lineLimit(1).privacySensitive()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Pieces

    private func latestLabel(lines: Int) -> some View {
        Group {
            if let latest = snapshot.recents.first {
                VStack(alignment: .leading, spacing: 0) {
                    Text(latest.title).font(.subheadline.weight(.semibold)).lineLimit(lines).privacySensitive()
                    lengthCaption(latest, font: .caption2).foregroundStyle(.secondary)
                }
            } else {
                Text("No transcripts yet").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .minimumScaleFactor(0.8)
    }

    @ViewBuilder
    private func lengthCaption(_ recent: WidgetSnapshot.Recent, font: Font) -> some View {
        let length = ParolaWidgetFormat.length(recent.durationSeconds)
        if !length.isEmpty { Text(length).font(font) }
    }

    private var recordButton: some View {
        Button(intent: StartRecordingIntent()) {
            Label("Record", systemImage: "mic.fill").font(.caption.weight(.semibold))
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
    }
}

struct ParolaWeekView: View {
    let entry: ParolaWidgetEntry

    private var snapshot: WidgetSnapshot { entry.snapshot }

    var body: some View {
        Group {
            if entry.recording != .idle {
                ParolaRecordingView(mode: entry.recording)
            } else {
                content
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("This week", systemImage: "chart.bar.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tint)
                .widgetAccentable()
            Spacer(minLength: 0)
            Text(snapshot.week.words, format: .number)
                .font(.system(.title, design: .rounded).weight(.bold))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text("words").font(.caption).foregroundStyle(.secondary)
            Text("\(snapshot.week.minutes) min")
                .font(.subheadline.weight(.semibold))
                .minimumScaleFactor(0.7)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum ParolaWidgetLink {
    static func open(_ id: String) -> URL {
        var components = URLComponents()
        components.scheme = "parola"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "entry", value: id)]
        return components.url ?? URL(string: "parola://open")!
    }
}

enum ParolaWidgetFormat {
    static func detail(date: Date, seconds: Double?) -> String {
        let day = date.formatted(.dateTime.day().month(.abbreviated))
        let length = length(seconds)
        return length.isEmpty ? day : "\(day) · \(length)"
    }

    static func length(_ seconds: Double?) -> String {
        guard let seconds, seconds > 0 else { return "" }
        let whole = Int(seconds.rounded())
        guard whole >= 60 else {
            return Duration.seconds(whole).formatted(.units(allowed: [.seconds], width: .abbreviated))
        }
        return Duration.seconds((whole + 30) / 60 * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}
