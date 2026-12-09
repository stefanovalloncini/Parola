import SwiftUI

extension TakeTitleState {
    var chipTitle: LocalizedStringKey {
        switch self {
        case .notTranscribed: "Not Transcribed"
        case .transcriptionFailed: "Transcription Failed"
        case .interrupted: "Interrupted"
        }
    }

    /// The audio is kept but the take holds no text: opening it offers the transcription. A take cut short has text.
    var hintsTranscribing: Bool { self != .interrupted }

    /// The line under a take with no text: how it gets some.
    static func transcribeHint(_ afterRecording: TakesAfterRecording.State?) -> String {
        switch afterRecording {
        case .waiting: String(localized: "Transcribes after the recording.")
        case .transcribing: String(localized: "Transcribing…")
        case nil: String(localized: "Open it to transcribe.")
        }
    }
}

struct TakeStateChip: View {
    let state: TakeTitleState
    var onAccent = false

    private var colours: (fill: Color, text: Color) {
        switch state {
        case .notTranscribed, .transcriptionFailed: DS.Color.warningChip
        case .interrupted: DS.Color.neutralChip
        }
    }

    var body: some View {
        Text(state.chipTitle)
            .font(DS.Font.caption)
            .foregroundStyle(onAccent ? DS.Color.onAccent : colours.text)
            .lineLimit(1)
            .padding(.horizontal, DS.Spacing.snug)
            .padding(.vertical, 1)
            .background(Capsule(style: .continuous).fill(onAccent ? DS.Color.onAccentWash : colours.fill))
            .fixedSize()
    }
}
