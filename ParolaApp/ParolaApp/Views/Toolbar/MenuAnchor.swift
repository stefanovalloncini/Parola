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

/// A toolbar button whose menu is built when it is pressed. A toolbar `Menu` builds every item, title and icon up front and
/// again whenever the toolbar folds an item in or out, which held a frame of a window resize for 40 to 100 ms per fold.
struct ToolbarMenuButton<Items: View, Face: View>: View {
    /// The item's title as the toolbar reads it, which finds the item when the press came from the keyboard or VoiceOver.
    let title: String
    let leaf: String
    var prepare: (() async -> Void)?
    @ViewBuilder let items: () -> Items
    @ViewBuilder let face: () -> Face

    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            guard let anchor = ToolbarItemMenu.anchor(titled: title) else { return }
            Task {
                await prepare?()
                ToolbarItemMenu.popUp(NSHostingMenu(rootView: items().environment(model)), under: anchor)
            }
        } label: {
            face()
        }
        .axLeaf(leaf)
    }
}

extension ToolbarMenuButton where Face == Label<Text, Image> {
    init(title: String, symbol: String, leaf: String, prepare: (() async -> Void)? = nil, @ViewBuilder items: @escaping () -> Items) {
        self.init(title: title, leaf: leaf, prepare: prepare, items: items) { Label(title, systemImage: symbol) }
    }
}

/// Where a pressed toolbar item's menu drops down: under its leading edge, as a toolbar menu of its own does.
@MainActor
enum ToolbarItemMenu {
    static func anchor(titled title: String) -> NSView? {
        let event = NSApp.currentEvent
        guard let window = event?.window ?? NSApp.keyWindow ?? NSApp.mainWindow, let toolbar = window.toolbar else { return nil }
        let shown = toolbar.items.filter { !$0.isHidden && $0.view != nil }
        if let event, event.window === window, event.type == .leftMouseUp || event.type == .leftMouseDown,
           let pressed = shown.first(where: { $0.view.map { $0.convert($0.bounds, to: nil).contains(event.locationInWindow) } ?? false }) {
            return pressed.view
        }
        return shown.first { $0.label == title }?.view
    }

    static func popUp(_ menu: NSMenu, under view: NSView) {
        let below = view.isFlipped ? view.bounds.maxY + MenuAnchor.gap : view.bounds.minY - MenuAnchor.gap
        menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.minX, y: below), in: view)
    }
}
