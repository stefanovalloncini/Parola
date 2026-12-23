import AppKit
import ParolaCore
import SwiftUI

/// Stands after the newest line of a run: lines that write themselves over and over, and stand still until the first words can come.
/// The page keeps room free under the text, which without them reads as the end.
struct RunTail: View {
    let host: TranscriptHost

    @Environment(AppModel.self) private var model
    @Environment(\.transcriptTextStep) private var textStep
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let state = State.of(phase: model.transcriptRoutePhase, stage: model.fileTranscribeStage)
        if host.isRunning, state != .none {
            VStack(alignment: .leading, spacing: textStep.leading) {
                ForEach(WritingLines.widths.indices, id: \.self) { _ in
                    Text(verbatim: " ").font(DS.Font.transcript(step: textStep, serif: false))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay { WritingLines(moves: state == .writing && !reduceMotion) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
        }
    }

    enum State {
        case waiting
        case writing
        /// The text is whole, and only its speakers or its endings are looked at.
        case none

        static func of(phase: AppModel.Phase, stage: TranscribeStage?) -> State {
            guard case .transcribing = phase else { return .waiting }
            return switch stage {
            case .preparingAudio: .waiting
            case .transcribing, .mixingTracks, nil: .writing
            case .checkingSignOffs, .checkingLanguages, .detectingSpeakers: .none
            }
        }
    }
}

/// Moved by the render server, like `ArrivalCover`: an animation drawn by the app would take from the transcription for the whole run.
private struct WritingLines: NSViewRepresentable {
    static let widths: [CGFloat] = [0.97, 0.88, 0.52]
    let moves: Bool

    func makeNSView(context: Context) -> LinesView {
        LinesView()
    }

    func updateNSView(_ view: LinesView, context: Context) {
        view.color = DS.Palette.pillFill.resolve(in: context.environment).cgColor
        view.moves = moves
    }

    final class LinesView: NSView {
        private static let seconds: Double = 5
        /// When each line begins and has been written, as shares of the round; then all rest, and fade for the next.
        private static let writing: [(from: Double, to: Double)] = [(0, 0.26), (0.26, 0.52), (0.52, 0.68)]
        private static let fadesFrom = 0.86

        private let lines = WritingLines.widths.map { _ in CALayer() }

        var color: CGColor? {
            didSet { CATransaction.withoutActions { lines.forEach { $0.backgroundColor = color } } }
        }

        var moves = false {
            didSet { if moves != oldValue { animate() } }
        }

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            lines.forEach {
                $0.anchorPoint = CGPoint(x: 0, y: 0.5)
                layer?.addSublayer($0)
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func layout() {
            super.layout()
            let row = bounds.height / CGFloat(lines.count)
            let height = (row * 0.38).rounded()
            CATransaction.withoutActions {
                for (index, line) in lines.enumerated() {
                    line.bounds = CGRect(x: 0, y: 0, width: (bounds.width * WritingLines.widths[index]).rounded(), height: height)
                    line.position = CGPoint(x: 0, y: row * (CGFloat(index) + 0.5))
                    line.cornerRadius = height / 2
                }
            }
            animate()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            animate()
        }

        private func animate() {
            lines.forEach { $0.removeAllAnimations() }
            layer?.removeAnimation(forKey: "fade")
            guard moves, window != nil, bounds.width > 0 else { return }
            for (line, time) in zip(lines, Self.writing) {
                let grow = CAKeyframeAnimation(keyPath: "bounds.size.width")
                grow.values = [0, 0, line.bounds.width, line.bounds.width]
                grow.keyTimes = [0, time.from, time.to, 1].map { NSNumber(value: $0) }
                grow.timingFunctions = [.linear, .easeInEaseOut, .linear].map { CAMediaTimingFunction(name: $0) }
                line.add(repeating(grow), forKey: "write")
            }
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [1, 1, 0]
            fade.keyTimes = [0, Self.fadesFrom, 1].map { NSNumber(value: $0) }
            layer?.add(repeating(fade), forKey: "fade")
        }

        private func repeating(_ animation: CAKeyframeAnimation) -> CAKeyframeAnimation {
            animation.duration = Self.seconds
            animation.repeatCount = .infinity
            return animation
        }
    }
}
