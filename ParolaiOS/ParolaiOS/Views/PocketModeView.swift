import SwiftUI
import UIKit

struct PocketModeView: View {
    let elapsed: () -> Double
    let isPaused: Bool
    let stop: () -> Void
    let leave: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let holdSeconds = 1.0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(ClockTime.string(elapsed()))
                        .font(.system(size: 44, weight: .light, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.45))
                        .accessibilityLabel(Text("Recording time"))
                        .accessibilityValue(Text(ClockTime.string(elapsed())))
                }
                Text(isPaused ? "Paused" : "Recording")
                    .font(.footnote)
                    .foregroundStyle(Color.white.opacity(0.55))
                    .padding(.top, DS.Spacing.snug)
                Spacer()
                HoldButton(seconds: Self.holdSeconds, ring: AnyShape(Circle().rotation(.degrees(-90))), reduceMotion: reduceMotion, action: stop) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.white)
                        .frame(width: 160, height: 160)
                        .background(Circle().fill(DS.Color.recordingFill))
                }
                .accessibilityLabel(Text("Stop and transcribe"))
                .accessibilityHint(Text("Press and hold for one second"))
                .accessibilityAction(named: Text("Stop and transcribe"), stop)
                Text("Hold to stop")
                    .font(.footnote)
                    .foregroundStyle(Color.white.opacity(0.55))
                    .padding(.top, DS.Spacing.regular)
                Spacer()
                HoldButton(seconds: Self.holdSeconds, ring: AnyShape(Capsule()), reduceMotion: reduceMotion, action: leave) {
                    Text("Hold to leave pocket mode")
                        .font(.footnote)
                        .foregroundStyle(Color.white.opacity(0.55))
                        .padding(.horizontal, DS.Spacing.large)
                        .padding(.vertical, DS.Spacing.regular)
                }
                .accessibilityLabel(Text("Leave pocket mode"))
                .accessibilityAction(named: Text("Leave pocket mode"), leave)
                .padding(.bottom, DS.Spacing.large)
            }
        }
        .multilineTextAlignment(.center)
        .background { TwoFingerDoubleTap(action: leave) }
        .accessibilityAction(.escape, leave)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
    }
}

private struct HoldButton<Label: View>: View {
    let seconds: Double
    let ring: AnyShape
    let reduceMotion: Bool
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var progress = 0.0

    var body: some View {
        label
            .overlay {
                ring
                    .trim(from: 0, to: progress)
                    .stroke(Color.white.opacity(0.6), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .opacity(progress > 0 ? 1 : 0)
            }
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: seconds, maximumDistance: 10) {
                progress = 0
                action()
            } onPressingChanged: { pressing in
                if reduceMotion {
                    withTransaction(Transaction(animation: nil)) { progress = pressing ? 1 : 0 }
                } else if pressing {
                    withAnimation(.linear(duration: seconds)) { progress = 1 }
                } else {
                    withAnimation(.easeOut(duration: 0.15)) { progress = 0 }
                }
            }
            .accessibilityAddTraits(.isButton)
    }
}

private struct TwoFingerDoubleTap: UIViewRepresentable {
    let action: () -> Void

    func makeUIView(context: Context) -> Anchor { Anchor() }

    func updateUIView(_ view: Anchor, context: Context) { view.action = action }

    static func dismantleUIView(_ view: Anchor, coordinator: ()) { view.detach() }

    final class Anchor: UIView {
        var action: () -> Void = {}
        private var recognizer: UITapGestureRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window else { return }
            let recognizer = UITapGestureRecognizer(target: self, action: #selector(fire))
            recognizer.numberOfTapsRequired = 2
            recognizer.numberOfTouchesRequired = 2
            recognizer.cancelsTouchesInView = false
            window.addGestureRecognizer(recognizer)
            self.recognizer = recognizer
        }

        func detach() {
            if let recognizer { recognizer.view?.removeGestureRecognizer(recognizer) }
            recognizer = nil
        }

        @objc private func fire() { action() }
    }
}
