import SwiftUI

/// The Stage's question once the call the take records has ended: the line, then Keep Recording and Finish.
struct StageCallEnd: View {
    let prompt: CallEndPrompt
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: DS.Spacing.small) {
            Label("Call ended. Finish recording?", systemImage: "phone.down.fill")
                .foregroundStyle(DS.Color.warningText)
                .fontWeight(.medium)
                .axLeaf("Stage.CallEnded")
            HStack(spacing: DS.Spacing.small) {
                Button("Keep Recording") { TakeRemote.keepRecording(model) }
                    .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                    .axLeaf("Stage.Button.KeepRecording")
                Button { TakeRemote.finish(model) } label: { FinishTitle(prompt: prompt) }
                    .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
                    .axLeaf("Stage.Button.Finish")
            }
        }
    }
}

/// "Finish", or "Finish · 8" while auto-stop counts down; its own view, so only it turns over with the seconds.
private struct FinishTitle: View {
    let prompt: CallEndPrompt

    var body: some View {
        if let finish = prompt.finishes {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text("Finish · \(TakeRemote.secondsLeft(until: finish, at: context.date))")
                    .monospacedDigit()
            }
        } else {
            Text("Finish")
        }
    }
}
