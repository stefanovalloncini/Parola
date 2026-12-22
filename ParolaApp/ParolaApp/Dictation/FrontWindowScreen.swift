import AppKit

/// The display the person is working on: the one that holds most of the front app's front window, else the main one.
enum FrontWindowScreen {
    @MainActor
    static func current() -> NSScreen? {
        let screens = NSScreen.screens
        guard screens.count > 1, let app = NSWorkspace.shared.frontmostApplication else { return NSScreen.main }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        guard let bounds = frontWindow(of: app.processIdentifier, in: windows) else { return NSScreen.main }
        let window = FocusedFieldLocator.appKitRect(fromTopLeft: bounds, primaryScreenHeight: screens[0].frame.height)
        return holder(of: window, among: screens.map(\.frame)).map { screens[$0] } ?? NSScreen.main
    }

    /// The bounds of the app's first ordinary window in a front-to-back list. Panels, menus and invisible helper windows don't count.
    static func frontWindow(of processID: pid_t, in windows: [[String: Any]]) -> CGRect? {
        for window in windows {
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == processID,
                  (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let dictionary = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary), bounds.width >= 50, bounds.height >= 50 else { continue }
            return bounds
        }
        return nil
    }

    static func holder(of window: NSRect, among screens: [NSRect]) -> Int? {
        let areas = screens.map { screen in
            let shared = screen.intersection(window)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        guard let most = areas.max(), most > 0 else { return nil }
        return areas.firstIndex(of: most)
    }
}
