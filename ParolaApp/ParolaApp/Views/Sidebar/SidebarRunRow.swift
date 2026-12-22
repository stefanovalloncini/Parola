import SwiftUI

/// The file or link on its way to its text, at the top of the sidebar until it is there: how far along it is, and the way back to its page.
struct SidebarRunRow: View {
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        if let model, let name = model.runRowName {
            let fraction = model.fileTranscribeStage == .transcribing ? model.fileTranscribeFraction : nil
            Face(name: name, fraction: fraction, isSelected: model.runIsOnScreen) { model.showRun() }
        }
    }

    struct Face: View {
        let name: String
        let fraction: Double?
        let isSelected: Bool
        let open: () -> Void

        var body: some View {
            Button(action: open) {
                Label {
                    HStack(spacing: DS.Spacing.small) {
                        Text(verbatim: name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(DS.Color.primaryText)
                        Spacer(minLength: DS.Spacing.small)
                        if let fraction {
                            Text(verbatim: AppFormat.percent(fraction))
                                .monospacedDigit()
                                .foregroundStyle(DS.Color.secondaryText)
                        }
                    }
                } icon: {
                    RunRing(fraction: fraction)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, SidebarRecordingRowFace.washInset)
                .padding(.vertical, DS.Spacing.snug)
                .rowChrome(selected: isSelected, hovered: false, selection: .wash(fill: DS.Color.selectionWash))
                .padding(.horizontal, -SidebarRecordingRowFace.washInset)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: name))
            .accessibilityValue(fraction.map { Text(verbatim: AppFormat.percent($0)) } ?? Text("In progress"))
            .accessibilityAddTraits(isSelected ? [.isSelected, .updatesFrequently] : .updatesFrequently)
        }
    }
}

/// How far a run is, as a ring; a quarter of it stands still while there is nothing to count.
private struct RunRing: View {
    let fraction: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(DS.Color.accent.opacity(0.26), lineWidth: 2.4)
            Circle()
                .trim(from: 0, to: max(0.02, fraction ?? 0.25))
                .stroke(DS.Color.accent, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 13, height: 13)
        .animation(reduceMotion ? nil : DS.Motion.progress, value: fraction)
        .accessibilityHidden(true)
    }
}
