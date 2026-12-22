import AppKit
import SwiftUI

/// A line of a run fades in as it arrives; every other row is plain.
struct RunArrival: ViewModifier {
    let isFresh: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay {
            if isFresh, !reduceMotion {
                ArrivalCover().allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

/// The page's colour over the line, thinning out on a layer the render server moves: lines come in several a second, and a fade drawn
/// by the app would redraw the window for the whole run.
private struct ArrivalCover: NSViewRepresentable {
    func makeNSView(context: Context) -> CoverView {
        CoverView()
    }

    func updateNSView(_ view: CoverView, context: Context) {
        view.color = DS.Palette.page.resolve(in: context.environment).cgColor
    }

    final class CoverView: NSView {
        private static let seconds: Double = 0.45
        private var hasFaded = false

        var color: CGColor? {
            didSet { CATransaction.withoutActions { layer?.backgroundColor = color } }
        }

        init() {
            super.init(frame: .zero)
            layer = CALayer()
            wantsLayer = true
            layer?.opacity = 0
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, !hasFaded else { return }
            hasFaded = true
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.duration = Self.seconds
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer?.add(fade, forKey: "arrival")
        }
    }
}
