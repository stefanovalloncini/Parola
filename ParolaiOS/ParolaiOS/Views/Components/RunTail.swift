import SwiftUI

/// Stands under the newest words while more can come: lines that write themselves over and over. Without them the room under the text
/// reads as its end. Held still under Reduce Motion, and until the first words can come.
struct RunTail: View {
    var lines = 3
    var moves = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(verbatim: Array(repeating: " ", count: lines).joined(separator: "\n"))
            .lineLimit(lines, reservesSpace: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay { WritingLines(count: lines, moves: moves && !reduceMotion) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Moved by the render server: an animation drawn by the app would take from the transcription, and from the battery, for the whole run.
private struct WritingLines: UIViewRepresentable {
    let count: Int
    let moves: Bool

    func makeUIView(context: Context) -> LinesView { LinesView(count: count) }

    func updateUIView(_ view: LinesView, context: Context) { view.moves = moves }

    final class LinesView: UIView {
        private static let widths: [CGFloat] = [0.97, 0.88, 0.52]
        private static let secondsPerLine = 1.0
        /// All lines rest once they are written, then fade for the next round.
        private static let rest = 0.8
        private static let fade = 0.4

        private let lines: [CALayer]

        var moves = false {
            didSet { if moves != oldValue { animate() } }
        }

        init(count: Int) {
            lines = (0..<count).map { _ in CALayer() }
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            for line in lines {
                line.anchorPoint = CGPoint(x: 0, y: 0.5)
                layer.addSublayer(line)
            }
            paint()
            registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (view: LinesView, _) in view.paint() }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        private func paint() {
            let color = UIColor.tertiarySystemFill.resolvedColor(with: traitCollection).cgColor
            for line in lines { line.backgroundColor = color }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let row = bounds.height / CGFloat(lines.count)
            let height = (row * 0.38).rounded()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (index, line) in lines.enumerated() {
                let width = Self.widths[(Self.widths.count - lines.count + index) % Self.widths.count]
                line.bounds = CGRect(x: 0, y: 0, width: (bounds.width * width).rounded(), height: height)
                line.position = CGPoint(x: 0, y: row * (CGFloat(index) + 0.5))
                line.cornerRadius = height / 2
            }
            CATransaction.commit()
            animate()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            animate()
        }

        private func animate() {
            for line in lines { line.removeAllAnimations() }
            layer.removeAnimation(forKey: "fade")
            guard moves, window != nil, bounds.width > 0 else { return }
            let writing = Self.secondsPerLine * Double(lines.count)
            let round = writing + Self.rest + Self.fade
            for (index, line) in lines.enumerated() {
                let from = Double(index) * Self.secondsPerLine
                let grow = CAKeyframeAnimation(keyPath: "bounds.size.width")
                grow.values = [0, 0, line.bounds.width, line.bounds.width]
                grow.keyTimes = [0, from / round, (from + Self.secondsPerLine) / round, 1].map { NSNumber(value: $0) }
                grow.timingFunctions = [.linear, .easeInEaseOut, .linear].map { CAMediaTimingFunction(name: $0) }
                line.add(repeating(grow, every: round), forKey: "write")
            }
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [1, 1, 0]
            fade.keyTimes = [0, NSNumber(value: 1 - Self.fade / round), 1]
            layer.add(repeating(fade, every: round), forKey: "fade")
        }

        private func repeating(_ animation: CAKeyframeAnimation, every seconds: Double) -> CAKeyframeAnimation {
            animation.duration = seconds
            animation.repeatCount = .infinity
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            // iOS drops a removable animation when the app leaves the screen.
            animation.isRemovedOnCompletion = false
            return animation
        }
    }
}
