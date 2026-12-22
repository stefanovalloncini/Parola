import SwiftUI
import UIKit

struct KeyboardView: View {
    let state: KeyboardState
    let onMic: () -> Void
    let onStop: () -> Void
    let onCancel: () -> Void
    let onInsertPending: () -> Void
    let onEndSession: () -> Void
    weak var inputModeTarget: UIInputViewController?
    let onReturn: () -> Void
    let onDelete: () -> Void
    let canRepeatDelete: () -> Bool

    var body: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 0)
            main
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if state.showsGlobe {
                    GlobeKey(controller: inputModeTarget)
                }
                Spacer()
                KeyButton(systemImage: "return", label: "Return", action: onReturn)
                RepeatingKeyButton(systemImage: "delete.left", label: "Delete", action: onDelete, canRepeat: canRepeatDelete)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 260)
    }

    private var opening: Bool {
        if case .opening = state.status { return true }
        return false
    }

    @ViewBuilder
    private var main: some View {
        switch state.status {
        case .needsAccess:
            VStack(spacing: 6) {
                Image(systemName: "lock.fill").font(.title2)
                Text("Allow Full Access in Settings › General › Keyboard › Keyboards › Parola")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
            .foregroundStyle(.secondary)
        case .listening:
            VStack(spacing: 10) {
                Button(action: onStop) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 30))
                        .frame(width: 84, height: 84)
                        .foregroundStyle(.white)
                        .background(Color.red, in: Circle())
                }
                .accessibilityLabel(Text("Stop"))
                Text("Listening…").font(.footnote).foregroundStyle(.secondary)
            }
        case .working:
            VStack(spacing: 10) {
                ProgressView().controlSize(.large).frame(width: 84, height: 84)
                Text("Writing it down…").font(.footnote).foregroundStyle(.secondary)
            }
        case .pending(let text):
            VStack(spacing: 10) {
                Text(text)
                    .font(.footnote)
                    .lineLimit(3)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 24)
                Button("Insert", action: onInsertPending)
                    .buttonStyle(.borderedProminent)
                Button("Dismiss", action: onCancel)
                    .font(.footnote)
            }
        case .failure(let message):
            VStack(spacing: 10) {
                Text(message)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 24)
                Button("Try again", action: onCancel)
                    .buttonStyle(.bordered)
            }
        case .idle, .opening:
            VStack(spacing: 10) {
                Button(action: opening ? onCancel : onMic) {
                    Image(systemName: opening ? "xmark" : "mic.fill")
                        .font(.system(size: 30))
                        .frame(width: 84, height: 84)
                        .foregroundStyle(.white)
                        .background(Color.accentColor, in: Circle())
                }
                .accessibilityLabel(Text("Dictate"))
                Text(opening ? "Opening Parola…" : "Tap to dictate")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if !opening {
                    sessionLine
                }
            }
        }
    }
}

private extension KeyboardView {
    @ViewBuilder
    var sessionLine: some View {
        if let endsAt = state.sessionEndsAt {
            HStack(spacing: 8) {
                Text("Mic on · session ends in \(Text(timerInterval: Date.now...max(endsAt, .now), countsDown: true))")
                    .monospacedDigit()
                Button("End", action: onEndSession)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
            Text("The first tap opens Parola, then you dictate from here.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }
}

private let keyFill = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
    ? UIColor(white: 1, alpha: 0.22) : UIColor(white: 1, alpha: 0.95) })

private struct GlobeKey: UIViewRepresentable {
    weak var controller: UIInputViewController?

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "globe", withConfiguration: UIImage.SymbolConfiguration(textStyle: .title3)), for: .normal)
        button.tintColor = .label
        button.backgroundColor = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.22) : UIColor(white: 1, alpha: 0.95) }
        button.layer.cornerRadius = 6
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.25
        button.layer.shadowRadius = 0
        button.layer.shadowOffset = CGSize(width: 0, height: 1)
        button.accessibilityLabel = String(localized: "Next keyboard")
        button.addTarget(controller, action: #selector(UIInputViewController.handleInputModeList(from:with:)), for: .allTouchEvents)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        CGSize(width: 56, height: 42)
    }
}

private struct KeyButton: View {
    let systemImage: String
    let label: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(.primary)
                .frame(width: 56, height: 42)
                .background(keyFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .shadow(color: .black.opacity(0.25), radius: 0, y: 1)
        }
        .accessibilityLabel(Text(label))
    }
}

private struct RepeatingKeyButton: View {
    let systemImage: String
    let label: LocalizedStringKey
    let action: () -> Void
    let canRepeat: () -> Bool
    @State private var repeater: Task<Void, Never>?
    @GestureState private var pressing = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.title3)
            .foregroundStyle(.primary)
            .frame(width: 56, height: 42)
            .background(keyFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 0, y: 1)
            .contentShape(Rectangle())
            .accessibilityLabel(Text(label))
            .accessibilityAddTraits(.isButton)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($pressing) { _, pressed, _ in pressed = true }
                    .onChanged { _ in begin() }
                    .onEnded { _ in stop() }
            )
            .onChange(of: pressing) { _, pressed in if !pressed { stop() } }
            .onDisappear(perform: stop)
    }

    private func begin() {
        guard repeater == nil else { return }
        action()
        repeater = Task {
            try? await Task.sleep(for: .milliseconds(400))
            while !Task.isCancelled, canRepeat() {
                action()
                try? await Task.sleep(for: .milliseconds(70))
            }
        }
    }

    private func stop() {
        repeater?.cancel()
        repeater = nil
    }
}
