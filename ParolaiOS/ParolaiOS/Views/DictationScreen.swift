#if PAROLA_KEYBOARD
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
                if dictation.phase == .ready, let endsAt = dictation.endsAt {
                    Text("The mic stays on while the session lasts. It ends in \(countdown(to: endsAt)) if you don’t dictate.")
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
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

    private func countdown(to endsAt: Date) -> Text {
        Text(timerInterval: Date.now...max(endsAt, .now), countsDown: true)
    }

    private func title(for phase: DictationSession.Phase) -> LocalizedStringKey {
        switch phase {
        case .listening: "Listening"
        case .working: "Writing it down"
        default: "Go back to your app"
        }
    }
}

/// Shown in the library while a keyboard session runs and its screen is closed.
struct DictationSessionBanner: View {
    let dictation: DictationSession

    var body: some View {
        if dictation.isActive, !dictation.showsScreen {
            HStack(spacing: DS.Spacing.regular) {
                Image(systemName: dictation.isCapturing ? "mic.fill" : "keyboard")
                    .foregroundStyle(dictation.isCapturing ? DS.Color.accentInk : .secondary)
                text
                    .font(.subheadline)
                    .monospacedDigit()
                Spacer(minLength: 0)
                Button("End") { dictation.end() }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(DS.Color.accentInk)
            }
            .padding(.horizontal, DS.Spacing.medium)
            .padding(.vertical, DS.Spacing.regular)
            .contentShape(Rectangle())
            .onTapGesture { dictation.showsScreen = true }
            .glassEffect(.regular, in: .rect(cornerRadius: DS.Radius.card))
            .padding(.horizontal, DS.Layout.screenMargin)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var text: Text {
        switch dictation.phase {
        case .listening: Text("Listening")
        case .working: Text("Writing it down")
        default:
            if let endsAt = dictation.endsAt {
                Text("Keyboard dictation, mic on · ends in \(Text(timerInterval: Date.now...max(endsAt, .now), countsDown: true))")
            } else {
                Text("Keyboard dictation, mic on")
            }
        }
    }
}
#endif
