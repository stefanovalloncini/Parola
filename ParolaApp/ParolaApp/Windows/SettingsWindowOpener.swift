import AppKit
import SwiftUI

/// Opens the Settings window through SwiftUI's own Settings… item: on macOS 27 the `showSettingsWindow:` action opens nothing while the window is closed.
@MainActor
enum SettingsWindowOpener {
    static func open() {
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu else { return }
        open(appMenu: appMenu)
    }

    /// Validates the item first, as ⌘, does: a disabled item, or one an app-modal alert holds, opens nothing.
    static func open(appMenu: NSMenu) {
        appMenu.update()
        guard let index = settingsItemIndex(in: appMenu) else { return }
        let item = appMenu.items[index]
        guard item.isEnabled, let action = item.action else { return }
        // Not performActionForItem: it flashes the menu bar title, and unhighlighting it flushes the new window's first layout outside the display cycle.
        NSApp.sendAction(action, to: item.target, from: item)
    }

    /// The item carries no identifier of its own; ⌘, is what marks it.
    static func settingsItemIndex(in appMenu: NSMenu) -> Int? {
        appMenu.items.firstIndex { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command }
    }
}

/// Marks the window the Settings scene's content sits in, for `SettingsWindowClassifier`, and gives it a title bar with the pane's name over its summary: on macOS 27 that window is titled with its pane and its identifier does not name Settings.
struct SettingsWindowMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> MarkerView { MarkerView() }

    func updateNSView(_ nsView: MarkerView, context: Context) {}

    final class MarkerView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            SettingsWindowClassifier.markedWindow = window
            // The Settings scene ignores windowToolbarStyle and leaves an empty band under a centered title.
            window.toolbarStyle = .unified
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
