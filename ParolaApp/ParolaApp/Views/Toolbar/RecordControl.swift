import SwiftUI
import ParolaCore

/// "● Record | ⌄" in the toolbar; a running take puts its session capsule in the same item, away from the Stage.
struct RecordControl: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var anchor = MenuAnchor()

    /// The microphone when the deployment allows it, else system audio; nil hides the control.
    static func primarySource(features: FeatureSet) -> AppModel.RecordSource? {
        if features.isEnabled(.micRecording) { return .microphone }
        if features.isEnabled(.meetings) { return .systemAudio }
        return nil
    }

    /// A menu holding only what the button already does would be a second way to the same take.
    static func offersModes(features: FeatureSet, detectedMeetingApp: String? = nil) -> Bool {
        let modes = [ParolaFeature.micRecording, .meetings, .liveCaptions, .dictation].filter(features.isEnabled).count
        return modes > 1 || (features.isEnabled(.meetings) && detectedMeetingApp != nil)
    }

    /// The meeting app the menu bar offers too; the model's own flag is set only while its alert blocks the window.
    static func detectedMeetingApp(for model: AppModel) -> String? {
        model.features.isEnabled(.meetings) ? model.detectedMeetingAppName : nil
    }

    var body: some View {
        let _ = BodyProbe.hit("RecordControl", model)
        let running = model.recording.map { $0.isRunning && model.recordingCountdown == nil } ?? false
        ZStack {
            if running, let take = model.recording {
                if SessionCapsule.shows(on: model) {
                    SessionCapsule(take: take)
                        .transition(.opacity)
                }
            } else if let source = Self.primarySource(features: model.features) {
                recordButton(source)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : DS.Motion.resize, value: running)
    }

    private var showsModes: Bool {
        Self.offersModes(features: model.features, detectedMeetingApp: Self.detectedMeetingApp(for: model))
    }

    private func recordButton(_ source: AppModel.RecordSource) -> some View {
        RecordCapsuleFace(
            showsModes: showsModes,
            iconOnly: model.transcriptToolbarShows && model.toolbarFit.tier.iconRecord,
            start: { model.startRecordingFromWindow(source: source) },
            showModes: { [model, anchor] in anchor.popUp(RecordModesMenu.menu(for: model)) }
        )
        .background(MenuAnchorView(anchor: anchor))
        .disabled(!model.canStartTake(source))
        .help(source == .microphone ? "Record from the microphone" : "Record system audio")
    }
}

/// The Record button as drawn: plain glass, the dot in red, and when modes exist a divider and a chevron that open their menu.
struct RecordCapsuleFace: View {
    let showsModes: Bool
    var iconOnly = false
    let start: () -> Void
    let showModes: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: start) {
                RecordButtonLabel(iconOnly: iconOnly)
                    .padding(.leading, 14)
                    .padding(.trailing, showsModes ? DS.Spacing.small : 14)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CapsuleSegmentStyle())
            .accessibilityLabel("Record")
            .axLeaf("Toolbar.Button.Record")
            if showsModes {
                CapsuleDivider()
                Button(action: showModes) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.leading, DS.Spacing.small)
                        .padding(.trailing, 12)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CapsuleSegmentStyle())
                .help("Recording options")
                .accessibilityLabel("Recording options")
                .axLeaf("Toolbar.Menu.RecordModes")
            }
        }
        .toolbarCapsule()
    }
}

/// The dot and "Record": the only red in the toolbar is the dot.
struct RecordButtonLabel: View {
    var iconOnly = false

    static let dotColor = DS.Color.recordingFill

    var body: some View {
        HStack(spacing: DS.Spacing.snug) {
            Image(systemName: "circle.fill")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Self.dotColor)
                .accessibilityHidden(true)
            if !iconOnly {
                Text("Record")
            }
        }
    }
}
