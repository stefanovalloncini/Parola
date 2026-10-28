import AppKit
import SwiftUI

enum LiveCaptionsWindow {
    nonisolated static func title(bundle: Bundle = .main) -> String {
        String(localized: "Live Captions", bundle: bundle)
    }

    @MainActor
    static func make<Content: View>(@ViewBuilder content: @escaping () -> Content) -> FloatingPanel {
        let panel = FloatingPanel(kind: .overlay, contentRect: NSRect(x: 0, y: 0, width: 640, height: 96), title: title())
        panel.minSize = NSSize(width: 480, height: 88)
        panel.host(content().floatingFace())
        return panel
    }
}
