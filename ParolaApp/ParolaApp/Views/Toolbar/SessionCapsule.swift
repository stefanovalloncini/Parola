import AppKit
import SwiftUI

/// The running take on every page but the Stage: "● 12:34 | Stop". The time goes back to the Stage; a narrow window drops the meter, never Stop.
struct SessionCapsule: View {
    let take: RecordingSession
    @Environment(AppModel.self) private var model
    @State private var isOnScreen = true

    nonisolated static let height: CGFloat = 36

    /// What VoiceOver reads for the time: what the take is doing, then its length in words.
    nonisolated static func label(
        for take: RecordingSession, now: Date, bundle: Bundle = .main, locale: Locale = AppFormat.locale
    ) -> String {
        TakeRemote.spokenStatus(for: take, at: now, bundle: bundle, locale: locale)
    }

    /// The Stage has its own clock and Stop, so the toolbar leaves the take to it.
    static func shows(on model: AppModel) -> Bool {
        ContentRoutes.routeID(for: model) != .stage
    }

    var body: some View {
        SessionCapsuleFace(
            take: take,
            showsMeter: model.toolbarFit.tier.showsMeter,
            isOnScreen: isOnScreen,
            showStage: { model.showStage() },
            stop: { TakeRemote.stopOrCancel(model, cancels: $0) }
        )
        .background(WindowShownReader { isOnScreen = $0 })
    }
}

/// The capsule as drawn: the Record button's plain glass, with only the dot in red.
struct SessionCapsuleFace: View {
    let take: RecordingSession
    let showsMeter: Bool
    let isOnScreen: Bool
    let showStage: () -> Void
    /// Told whether the button read Cancel when it was clicked.
    let stop: (_ cancels: Bool) -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if isOnScreen, take.state == .recording, let origin = take.clockOrigin {
            TimelineView(.periodic(from: origin, by: 1)) { context in
                capsule(at: context.date)
            }
        } else {
            capsule(at: Date())
        }
    }

    private func capsule(at now: Date) -> some View {
        HStack(spacing: 0) {
            Button(action: showStage) {
                HStack(spacing: DS.Spacing.snug) {
                    dot
                    Text(verbatim: TakeRemote.clock(for: take, now: now))
                        .font(DS.Font.takeTimerCompact)
                    if take.isPaused {
                        Text("Paused")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, showsLevel ? DS.Spacing.small : 10)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(SessionCapsuleButtonStyle())
            .help("Show Recording")
            .accessibilityLabel(Text(verbatim: SessionCapsule.label(for: take, now: now)))
            .accessibilityHint("Show Recording")
            .accessibilityAddTraits(.updatesFrequently)
            .axLeaf("Toolbar.Button.SessionTime")
            if showsLevel {
                SessionMeter(isOnScreen: isOnScreen)
                    .padding(.trailing, 10)
            }
            Capsule()
                .fill(.primary.opacity(contrast == .increased ? 0.5 : 0.25))
                .frame(width: 1, height: 14)
                .accessibilityHidden(true)
            stopButton
        }
        .foregroundStyle(.primary)
        .frame(height: SessionCapsule.height)
        .glassEffect(.regular, in: .capsule)
        .overlay {
            if contrast == .increased {
                Capsule()
                    .strokeBorder(.primary.opacity(0.5), lineWidth: 1)
                    .accessibilityHidden(true)
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private var stopButton: some View {
        let starting = take.isArming
        Button { stop(starting) } label: {
            Text(starting ? "Cancel" : "Stop")
                .padding(.leading, 10)
                .padding(.trailing, 14)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(SessionCapsuleButtonStyle())
        .disabled(take.state == .finishing)
        .help(starting ? "Cancel the recording before it starts." : "Stop recording and transcribe.")
        .accessibilityLabel(Text(verbatim: TakeRemote.endTitle(for: take)))
        .axLeaf("Toolbar.Button.SessionStop")
    }

    /// The meter shows a capture that can still move; a paused take says so in words instead.
    private var showsLevel: Bool {
        showsMeter && (take.state == .recording || take.isArming)
    }

    @ViewBuilder
    private var dot: some View {
        switch take.state {
        case .recording:
            RecDot(color: RecordButtonLabel.dotColor, pulsesFrom: isOnScreen ? take.clockOrigin : nil)
        case .paused:
            RecDot(color: DS.Palette.warning)
        default:
            RecDot(color: .secondary)
        }
    }
}

/// The glass holds still; the labels dim while pressed or disabled.
private struct SessionCapsuleButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : DS.Opacity.disabled)
    }
}

/// The take's last two seconds of level, on the Stage band's curve.
struct SessionMeter: View {
    let isOnScreen: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        LiveLevelBars(
            model: model,
            style: .capsule,
            ink: .primary.opacity(contrast == .increased ? 0.85 : 0.5),
            follows: isOnScreen,
            identifier: "Toolbar.Meter.SessionLevel"
        )
    }
}
