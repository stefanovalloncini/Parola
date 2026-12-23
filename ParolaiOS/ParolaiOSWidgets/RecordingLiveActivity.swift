import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct RecordingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
            RecordingLockScreenView(state: context.shownState)
                .padding(16)
                .activityBackgroundTint(nil)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    RecordingDot(state: context.shownState)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    RecordingClock(state: context.shownState).font(.title3.weight(.medium))
                }
                DynamicIslandExpandedRegion(.center) {
                    RecordingLevelStrip(levels: context.shownState.levels, height: 16)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        if let line = context.shownState.line {
                            RecordingLastLine(line: line)
                        } else {
                            RecordingStatusLine(state: context.shownState)
                        }
                        RecordingButtons(state: context.shownState)
                    }
                }
            } compactLeading: {
                RecordingDot(state: context.shownState)
            } compactTrailing: {
                RecordingClock(state: context.shownState).frame(maxWidth: 56)
            } minimal: {
                RecordingDot(state: context.shownState)
            }
        }
    }
}

private typealias ActivityState = RecordingActivityAttributes.ContentState

private extension ActivityViewContext where Attributes == RecordingActivityAttributes {
    /// A card gone stale lost its app and the recording with it, so its clock must not run on.
    var shownState: ActivityState {
        guard isStale else { return state }
        var ended = state
        ended.phase = .stopped
        ended.line = nil
        ended.levels = nil
        return ended
    }
}

private struct RecordingLockScreenView: View {
    let state: ActivityState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                RecordingDot(state: state)
                RecordingStatusLine(state: state)
                Spacer()
                RecordingClock(state: state).font(.title2.weight(.medium))
            }
            RecordingLevelStrip(levels: state.levels, height: 20)
            if let line = state.line {
                RecordingLastLine(line: line)
            }
            RecordingButtons(state: state)
        }
    }
}

private struct RecordingLastLine: View {
    let line: String

    var body: some View {
        Text(verbatim: line)
            .font(.subheadline)
            .lineLimit(2)
            .truncationMode(.head)
            .frame(maxWidth: .infinity, alignment: .leading)
            .privacySensitive()
    }
}

private struct RecordingLevelStrip: View {
    let levels: [UInt8]?
    let height: CGFloat

    var body: some View {
        if let levels, !levels.isEmpty {
            HStack(alignment: .center, spacing: 2) {
                ForEach(levels.indices, id: \.self) { index in
                    Capsule()
                        .fill(Color.red)
                        .frame(maxWidth: .infinity)
                        .frame(height: 2 + (height - 2) * CGFloat(levels[index]) / 255)
                }
            }
            .frame(height: height)
            .accessibilityHidden(true)
        }
    }
}

private struct RecordingDot: View {
    let state: ActivityState

    var body: some View {
        Image(systemName: "record.circle.fill")
            .foregroundStyle(state.phase == .recording ? Color.red : Color.secondary)
            .symbolEffect(.pulse, isActive: state.phase == .recording)
    }
}

private struct RecordingClock: View {
    let state: ActivityState

    var body: some View {
        Group {
            if state.phase == .recording {
                Text(state.timerStart, style: .timer)
            } else {
                Text(ClockTime.string(state.elapsed))
            }
        }
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
    }
}

private struct RecordingStatusLine: View {
    let state: ActivityState

    var body: some View {
        switch state.phase {
        case .starting: Text("Getting ready…", tableName: "RecordingActivity")
        case .recording: Text("REC", tableName: "RecordingActivity").fontWeight(.bold)
        case .paused: Text(state.note ?? String(localized: "PAUSED", table: "RecordingActivity")).fontWeight(.bold)
        case .saving: Text("Finishing…", tableName: "RecordingActivity")
        case .saved: Text("Saved", tableName: "RecordingActivity")
        case .stopped: Text("Stopped", tableName: "RecordingActivity")
        }
    }
}

private struct RecordingButtons: View {
    let state: ActivityState

    var body: some View {
        if state.phase == .starting || state.phase == .recording || state.phase == .paused {
            ViewThatFits(in: .horizontal) {
                buttons(spacing: 12)
                buttons(spacing: 8).font(.footnote.weight(.medium))
                buttons(spacing: 8).font(.footnote.weight(.medium)).labelStyle(.titleOnly)
                buttons(spacing: 12).labelStyle(.iconOnly)
            }
        }
    }

    private func buttons(spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            Group {
                if state.phase == .paused {
                    Button(intent: ResumeTakeIntent()) {
                        Label { Text("Resume", tableName: "RecordingActivity") } icon: { Image(systemName: "play.fill") }
                    }
                } else if state.phase == .recording {
                    Button(intent: PauseTakeIntent()) {
                        Label { Text("Pause", tableName: "RecordingActivity") } icon: { Image(systemName: "pause.fill") }
                    }
                }
                if state.phase != .starting {
                    Button(intent: MarkMomentIntent()) {
                        Label { Text("Mark", tableName: "RecordingActivity") } icon: { Image(systemName: "flag.fill") }
                    }
                }
            }
            .buttonStyle(.bordered)
            .tint(.primary)
            Button(intent: StopTakeIntent()) {
                Label { Text("Stop", tableName: "RecordingActivity") } icon: { Image(systemName: "stop.fill") }
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        }
        .lineLimit(1)
    }
}
