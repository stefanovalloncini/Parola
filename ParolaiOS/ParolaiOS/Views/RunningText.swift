import ParolaCore
import SwiftUI

/// A recording on its way to its text: the step it is at, and the words so far with more on the way.
struct RunningText: View {
    let phase: TranscriptionCoordinator.Phase
    let progress: FileRunProgress
    let stop: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.large) {
            VStack(alignment: .leading, spacing: DS.Spacing.regular) {
                RunStep(phase: phase, progress: progress)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.updatesFrequently)
                Text("You can leave this page while it is written.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let note = model.backgroundRuns.foregroundOnlyNote ?? model.backgroundRuns.timeNote {
                    Text(verbatim: note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button("Stop", action: stop)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
            }
            LazyVStack(alignment: .leading, spacing: DS.Spacing.medium) {
                ForEach(Array(progress.lines.enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line.text.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
            switch progress.stage {
            case .checkingSignOffs, .checkingLanguages, .detectingSpeakers: EmptyView()
            case .transcribing, .mixingTracks: RunTail()
            case .preparingAudio, nil: RunTail(moves: false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
