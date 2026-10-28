import AppKit
import SwiftUI

@MainActor
@Observable
final class ScratchpadController {
    var text: String = ""
    private(set) var isFading = false
    private(set) var justCopied = false

    @ObservationIgnored private var panel: FloatingPanel?
    @ObservationIgnored private var clearTask: Task<Void, Never>?
    @ObservationIgnored private var copiedTask: Task<Void, Never>?

    var isOpen: Bool { panel != nil }

    func toggle() {
        if panel == nil {
            open()
        } else {
            close()
        }
    }

    /// The text fades out, and ⌘Z in the panel brings it back.
    func clear() {
        let previous = text
        guard !previous.isEmpty else { return }
        clearTask?.cancel()
        clearTask = Task { [weak self] in
            guard let self else { return }
            isFading = true
            if !FloatingPanel.reducesMotion { try? await Task.sleep(for: .milliseconds(150)) }
            text = ""
            isFading = false
            panel?.undoManager?.registerUndo(withTarget: self) { target in
                MainActor.assumeIsolated { target.text = previous }
            }
        }
    }

    func copyToPasteboard() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        justCopied = true
        copiedTask?.cancel()
        copiedTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { self?.justCopied = false }
        }
    }

    private func open() {
        let p = FloatingPanel(
            kind: .utility,
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 320),
            title: String(localized: "Scratchpad"),
            autosaveName: "Scratchpad"
        )
        p.minSize = NSSize(width: 300, height: 200)
        p.titleVisibility = .visible
        p.host(ScratchpadView(controller: self))
        let controls = NSHostingView(rootView: ScratchpadTitleControls(controller: self))
        controls.frame.size = controls.fittingSize
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .trailing
        accessory.view = controls
        p.addTitlebarAccessoryViewController(accessory)
        p.delegate = ScratchpadController.WindowCloseProxy.shared
        ScratchpadController.WindowCloseProxy.shared.onClose = { [weak self] in self?.panel = nil }
        panel = p
        p.show()
    }

    private func close() {
        panel?.orderOut(nil)
        panel = nil
    }

    @MainActor
    private final class WindowCloseProxy: NSObject, NSWindowDelegate {
        static let shared = WindowCloseProxy()
        var onClose: (() -> Void)?

        func windowWillClose(_ notification: Notification) {
            onClose?()
        }
    }
}
