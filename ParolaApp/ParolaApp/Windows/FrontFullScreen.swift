import AppKit

/// Whether the app in front, when it isn't Parola, fills a screen as a full-screen app does: a normal-level window the size of the screen, or of the part below the camera housing.
enum FrontFullScreen {
    struct Window: Equatable {
        let ownerPID: pid_t
        let layer: Int
        let bounds: CGRect
    }

    /// Window bounds have their origin at the top left of the menu bar screen; `NSScreen.frame` has it at the bottom left.
    static func bounds(filling screen: NSRect, cameraHousing: CGFloat, primaryHeight: CGFloat) -> [CGRect] {
        let whole = CGRect(x: screen.minX, y: primaryHeight - screen.maxY, width: screen.width, height: screen.height)
        guard cameraHousing > 0 else { return [whole] }
        return [whole, CGRect(x: whole.minX, y: whole.minY + cameraHousing, width: whole.width, height: whole.height - cameraHousing)]
    }

    static func fills(_ candidates: [CGRect], frontPID: pid_t?, ownPID: pid_t, windows: [Window]) -> Bool {
        guard let frontPID, frontPID != ownPID else { return false }
        return windows.contains { window in
            window.ownerPID == frontPID && window.layer == 0 && candidates.contains { matches($0, window.bounds) }
        }
    }

    /// Reads the window list now, for the screen that holds most of `frame`, or the main screen without one.
    @MainActor
    static func covers(_ frame: NSRect?) -> Bool {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, front != own,
              let screen = screen(holding: frame), let primary = NSScreen.screens.first else { return false }
        let candidates = bounds(filling: screen.frame, cameraHousing: screen.safeAreaInsets.top, primaryHeight: primary.frame.height)
        return fills(candidates, frontPID: front, ownPID: own, windows: windows(of: front))
    }

    private static func matches(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }

    @MainActor
    private static func screen(holding frame: NSRect?) -> NSScreen? {
        guard let frame else { return NSScreen.main }
        func overlap(_ screen: NSScreen) -> CGFloat {
            let shared = screen.frame.intersection(frame)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        return NSScreen.screens.max { overlap($0) < overlap($1) }
    }

    private static func windows(of pid: pid_t) -> [Window] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard let owner = info[kCGWindowOwnerPID as String] as? pid_t, owner == pid,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            return Window(ownerPID: owner, layer: layer, bounds: rect)
        }
    }
}
