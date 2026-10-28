import AppKit
import SwiftUI

/// Where a menu opens: under the leading edge of the control that owns the view, as a native split button's menu does.
@MainActor
final class MenuAnchor {
    fileprivate weak var view: NSView?

    static let gap: CGFloat = 6

    /// Opens on the next turn, so the press that asked for it returns before the menu starts tracking.
    func popUp(_ menu: NSMenu) {
        DispatchQueue.main.async { [weak view] in
            guard let view else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + Self.gap), in: view)
        }
    }
}

struct MenuAnchorView: NSViewRepresentable {
    let anchor: MenuAnchor

    func makeNSView(context: Context) -> NSView {
        let view = FlippedView()
        anchor.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
