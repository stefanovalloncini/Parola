import SwiftUI

/// "Finish", or a ring and "Finish · 8" while auto-stop counts down; its own view, so only it turns over with the seconds.
struct StageFinishLabel: View {
    let prompt: CallEndPrompt

    var body: some View {
        if let finish = prompt.finishes {
            TimelineView(.periodic(from: finish.addingTimeInterval(-TakeRemote.countdownSeconds), by: 1)) { context in
                let left = TakeRemote.secondsLeft(until: finish, at: context.date)
                HStack(spacing: DS.Spacing.snug) {
                    CountdownRing(fraction: TakeRemote.countdownFraction(until: finish, at: context.date))
                        .frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                    Text("Finish · \(left)")
                        .monospacedDigit()
                }
            }
        } else {
            Text("Finish")
        }
    }
}

/// A white ring that runs out clockwise; it steps once a second on a layer, so no frame of it is drawn by SwiftUI.
struct CountdownRing: NSViewRepresentable {
    let fraction: Double

    func makeNSView(context: Context) -> RingView {
        RingView()
    }

    func updateNSView(_ view: RingView, context: Context) {
        view.fraction = fraction
    }

    final class RingView: NSView {
        private let ring = CAShapeLayer()

        var fraction: Double = 1 {
            didSet {
                guard fraction != oldValue else { return }
                step()
            }
        }

        init() {
            super.init(frame: .zero)
            layer = CALayer()
            wantsLayer = true
            ring.fillColor = nil
            ring.strokeColor = NSColor.white.cgColor
            ring.lineWidth = 2
            ring.lineCap = .round
            layer?.addSublayer(ring)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func layout() {
            super.layout()
            let inset = ring.lineWidth / 2
            let box = bounds.insetBy(dx: inset, dy: inset)
            let path = CGMutablePath()
            path.addArc(
                center: CGPoint(x: box.midX, y: box.midY), radius: box.width / 2,
                startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true
            )
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ring.frame = bounds
            ring.path = path
            ring.strokeEnd = fraction
            CATransaction.commit()
        }

        private func step() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ring.strokeEnd = fraction
            CATransaction.commit()
        }
    }
}
