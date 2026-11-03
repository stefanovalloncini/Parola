import AppIntents
import SwiftUI
import WidgetKit

struct ParolaRecordingView: View {
    @Environment(\.widgetFamily) private var family
    let mode: WidgetRecordingMode

    private var isPaused: Bool {
        if case .still(_, let paused) = mode { return paused }
        return false
    }

    var body: some View {
        switch family {
        case .accessoryCircular:
            circular
        case .accessoryRectangular:
            rectangular
        case .systemMedium:
            medium
        default:
            panel
        }
    }

    private var circular: some View {
        Button(intent: StopTakeIntent()) {
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: "stop.fill").widgetAccentable()
                    TakeClock(mode: mode).font(.caption2).minimumScaleFactor(0.5).lineLimit(1)
                }
                .padding(4)
            }
        }
        .buttonStyle(.plain)
    }

    private var rectangular: some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                status.font(.caption)
                TakeClock(mode: mode).font(.title3.weight(.semibold)).lineLimit(1).widgetAccentable()
            }
            Spacer(minLength: 0)
            Button(intent: StopTakeIntent()) {
                Image(systemName: "stop.fill").widgetAccentable()
            }
        }
    }

    private var medium: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                status.font(.caption.weight(.semibold))
                Spacer(minLength: 0)
                TakeClock(mode: mode).font(.system(size: 44, weight: .semibold, design: .rounded)).minimumScaleFactor(0.6).lineLimit(1)
            }
            Spacer(minLength: 0)
            stopButton
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 6) {
            status.font(.caption.weight(.semibold))
            Spacer(minLength: 0)
            TakeClock(mode: mode)
                .font(.system(size: family == .systemSmall ? 34 : 56, weight: .semibold, design: .rounded))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            stopButton
        }
    }

    private var status: some View {
        Label {
            Text(isPaused ? "Paused" : "Recording", tableName: "RecordingActivity")
        } icon: {
            Image(systemName: "record.circle.fill").foregroundStyle(isPaused ? Color.secondary : Color.red).widgetAccentable()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var stopButton: some View {
        Button(intent: StopTakeIntent()) {
            Label {
                Text("Stop", tableName: "RecordingActivity")
            } icon: {
                Image(systemName: "stop.fill")
            }
            .font(.caption.weight(.semibold))
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .tint(.red)
    }
}

private struct TakeClock: View {
    let mode: WidgetRecordingMode

    var body: some View {
        Group {
            switch mode {
            case .running(let since):
                Text(timerInterval: since...since.addingTimeInterval(86_400), pauseTime: nil, countsDown: false, showsHours: true)
            case .still(let elapsed, _):
                Text(ClockTime.string(elapsed))
            case .idle:
                EmptyView()
            }
        }
        .monospacedDigit()
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
