import ParolaCore
import SwiftUI
import WidgetKit

// MARK: - Last Transcript

struct LastTranscriptContent: View {
    let snapshot: DesktopWidgetSnapshot?
    let isMedium: Bool
    let isFullColor: Bool

    static func link(for snapshot: DesktopWidgetSnapshot?) -> URL {
        let scheme = AppVariant.current.urlScheme
        guard let latest = snapshot?.latest else { return DesktopWidgetLink.app(scheme: scheme) }
        return DesktopWidgetLink.open(entry: latest.id, scheme: scheme)
    }

    var body: some View {
        if let snapshot {
            VStack(alignment: .leading, spacing: isMedium ? 6 : 4) {
                header
                if let latest = snapshot.latest {
                    if !isMedium { Spacer(minLength: 0) }
                    transcript(latest)
                } else {
                    Spacer(minLength: 0)
                    Text("No transcripts yet").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            OpenParolaContent(isFullColor: isFullColor)
        }
    }

    @ViewBuilder
    private var header: some View {
        if isMedium {
            Label("Last Transcript", systemImage: "waveform")
                .font(.caption.weight(.semibold))
                .foregroundStyle(WidgetInk.accent(isFullColor))
                .widgetAccentable()
        } else {
            WidgetGlyph(systemName: "waveform", isFullColor: isFullColor)
        }
    }

    private func transcript(_ latest: DesktopWidgetSnapshot.Latest) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title = latest.title {
                Text(verbatim: title).font(.headline).lineLimit(2)
                if let firstLine = latest.firstLine {
                    Text(verbatim: firstLine)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(isMedium ? 3 : 2)
                }
            } else {
                Text(latest.date, format: .dateTime.day().month(.abbreviated).hour().minute()).font(.headline).lineLimit(1)
            }
            if isMedium { Spacer(minLength: 0) }
            let footer = latest.title == nil
                ? WidgetFormat.length(latest.durationSeconds)
                : WidgetFormat.detail(date: latest.date, seconds: latest.durationSeconds)
            if !footer.isEmpty {
                Text(verbatim: footer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, latest.title == nil ? 0 : 2)
            }
        }
        .minimumScaleFactor(0.85)
    }
}

// MARK: - Record

struct RecordContent: View {
    let snapshot: DesktopWidgetSnapshot?
    let isFullColor: Bool

    static func link(for snapshot: DesktopWidgetSnapshot?) -> URL {
        let scheme = AppVariant.current.urlScheme
        guard snapshot?.canRecord != false || snapshot?.take != nil else { return DesktopWidgetLink.app(scheme: scheme) }
        return DesktopWidgetLink.record(scheme: scheme, key: DesktopWidgetStore.linkKey(in: DesktopWidgetStore.containerURL))
    }

    var body: some View {
        if let take = snapshot?.take {
            TakeContent(take: take, isFullColor: isFullColor)
        } else if snapshot?.canRecord == false {
            OpenParolaContent(isFullColor: isFullColor)
        } else {
            VStack(spacing: 10) {
                ZStack {
                    Circle().fill(WidgetInk.buttonFill(isFullColor))
                    Image(systemName: "mic.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(WidgetInk.onButton(isFullColor))
                        .widgetAccentable()
                }
                .frame(width: 64, height: 64)
                Text("Record").font(.headline)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct TakeContent: View {
    let take: DesktopWidgetSnapshot.Take
    let isFullColor: Bool

    private var isPaused: Bool {
        if case .paused = take { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                if isPaused { Text("Paused") } else { Text("Recording") }
            } icon: {
                Image(systemName: isPaused ? "pause.circle.fill" : "record.circle.fill")
                    .foregroundStyle(WidgetInk.recording(isFullColor, paused: isPaused))
                    .widgetAccentable()
            }
            .font(.caption.weight(.semibold))
            Spacer(minLength: 0)
            clock
                .font(.system(size: 34, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var clock: some View {
        switch take {
        case .running(let clockStart):
            Text(timerInterval: clockStart...clockStart.addingTimeInterval(7 * 86_400), countsDown: false, showsHours: true)
        case .paused(let elapsed):
            Text(verbatim: WidgetFormat.clock(elapsed))
        }
    }
}

// MARK: - Today

struct TodayContent: View {
    let snapshot: DesktopWidgetSnapshot?
    let isFullColor: Bool

    var body: some View {
        if let today = snapshot?.today {
            VStack(alignment: .leading, spacing: 2) {
                Label("Today", systemImage: "chart.bar.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WidgetInk.accent(isFullColor))
                    .widgetAccentable()
                Spacer(minLength: 0)
                if let words = today.wordsDictated {
                    figure("Words dictated", value: Text(words, format: .number), large: false)
                    Spacer(minLength: 0).frame(maxHeight: 6)
                }
                figure("Audio transcribed", value: Text(verbatim: WidgetFormat.minutes(today.minutesTranscribed)), large: today.wordsDictated == nil)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            OpenParolaContent(isFullColor: isFullColor)
        }
    }

    private func figure(_ label: LocalizedStringKey, value: Text, large: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            value
                .font(.system(large ? .title : .title2, design: .rounded).weight(.bold))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
        }
    }
}

// MARK: - Pieces

/// What a widget shows with nothing to read, as in a build signed to run locally: a way into the app.
struct OpenParolaContent: View {
    let isFullColor: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            WidgetGlyph(systemName: "waveform", isFullColor: isFullColor)
            Spacer(minLength: 0)
            Text("Open Parola").font(.headline)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

struct WidgetGlyph: View {
    let systemName: String
    let isFullColor: Bool

    var body: some View {
        Image(systemName: systemName)
            .font(.title2.weight(.semibold))
            .foregroundStyle(WidgetInk.accent(isFullColor))
            .widgetAccentable()
    }
}

/// The brand colours in full colour; in the desktop's faded and tinted styles the system recolours, so plain text styles stand in.
enum WidgetInk {
    static func accent(_ isFullColor: Bool) -> AnyShapeStyle {
        isFullColor ? AnyShapeStyle(BrandInk(pair: BrandPalette.accentInk)) : AnyShapeStyle(.primary)
    }

    static func buttonFill(_ isFullColor: Bool) -> AnyShapeStyle {
        isFullColor ? AnyShapeStyle(BrandInk(pair: BrandPalette.accentFill)) : AnyShapeStyle(.primary.opacity(0.18))
    }

    static func onButton(_ isFullColor: Bool) -> AnyShapeStyle {
        isFullColor ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary)
    }

    static func recording(_ isFullColor: Bool, paused: Bool) -> AnyShapeStyle {
        guard isFullColor, !paused else { return AnyShapeStyle(.secondary) }
        return AnyShapeStyle(BrandInk(pair: BrandPalette.recordingFill))
    }
}

/// One of the brand's light and dark pairs, picked by the appearance the widget is drawn in.
struct BrandInk: ShapeStyle {
    let pair: BrandPalette.Pair

    func resolve(in environment: EnvironmentValues) -> Color {
        let shade = environment.colorScheme == .dark ? pair.dark : pair.light
        return Color(.sRGB, red: shade.r, green: shade.g, blue: shade.b, opacity: shade.a)
    }
}

enum WidgetFormat {
    static func detail(date: Date, seconds: Double?) -> String {
        let day = date.formatted(.dateTime.day().month(.abbreviated))
        let length = length(seconds)
        return length.isEmpty ? day : "\(day) · \(length)"
    }

    static func length(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds > 0 else { return "" }
        let whole = Int(seconds.rounded())
        guard whole >= 60 else {
            return Duration.seconds(whole).formatted(.units(allowed: [.seconds], width: .abbreviated))
        }
        return Duration.seconds((whole + 30) / 60 * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    static func minutes(_ minutes: Int) -> String {
        Duration.seconds(max(0, minutes) * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    static func clock(_ seconds: Double) -> String {
        let whole = Int(max(0, seconds).rounded(.towardZero))
        let pattern: Duration.TimeFormatStyle.Pattern = whole >= 3_600 ? .hourMinuteSecond : .minuteSecond
        return Duration.seconds(whole).formatted(.time(pattern: pattern))
    }
}
