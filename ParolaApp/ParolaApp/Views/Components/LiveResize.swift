import AppKit
import Combine

/// A window being dragged to a new size. Changes that rebuild views wait for the drag to end: each one costs several frames.
enum LiveResize {
    @MainActor static var isActive: Bool {
        NSApp.windows.contains { $0.inLiveResize }
    }

    static var didEnd: NotificationCenter.Publisher {
        NotificationCenter.default.publisher(for: NSWindow.didEndLiveResizeNotification)
    }
}
