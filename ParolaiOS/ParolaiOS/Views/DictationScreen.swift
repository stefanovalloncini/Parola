import SwiftUI

struct DictationScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let dictation = model.dictation
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: dictation.isActive ? "mic.fill" : "mic.slash")
                .font(.system(size: 56))
                .foregroundStyle(dictation.isActive ? Color.accentColor : .secondary)
                .symbolEffect(.pulse, isActive: dictation.phase == .listening)
            if let notice = dictation.notice {
                Text(notice)
                    .multilineTextAlignment(.center)
            } else {
                Text(title(for: dictation.phase))
                    .font(.title2.weight(.semibold))
                Text(dictation.isCapturing
                    ? "Go back to your app and talk. Tap Stop on the keyboard when you’re done."
                    : "Open any app and tap the mic on the Parola keyboard.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Spacer()
            VStack(spacing: 12) {
                if dictation.isActive {
                    Button("Stop dictating") { dictation.end() }
                        .buttonStyle(.borderedProminent)
                }
                if dictation.isActive {
                    Button("Close") { dictation.showsScreen = false }
                        .buttonStyle(.bordered)
                } else {
                    Button("Close") { dictation.showsScreen = false }
                        .buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.large)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }

    private func title(for phase: DictationSession.Phase) -> LocalizedStringKey {
        switch phase {
        case .listening: "Listening"
        case .working: "Writing it down"
        default: "Go back to your app"
        }
    }
}
