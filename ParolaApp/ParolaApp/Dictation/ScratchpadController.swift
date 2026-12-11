import AppKit
import ParolaDictation
import SwiftUI

@MainActor
@Observable
final class ScratchpadController {
    var text: String = ""
    private(set) var isFading = false
    private(set) var justCopied = false
    private(set) var justSaved = false
    /// A Record and Copy take is under way, from the press until its text lands or it ends without any.
    var isRecording = false

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored var pasteboard: NSPasteboard = .general
    @ObservationIgnored private let autosaveName: String?
    @ObservationIgnored private var panel: FloatingPanel?
    @ObservationIgnored private var clearTask: Task<Void, Never>?
    @ObservationIgnored private var copiedTask: Task<Void, Never>?
    @ObservationIgnored private var savedTask: Task<Void, Never>?

    init(autosaveName: String? = "Scratchpad") {
        self.autosaveName = autosaveName
    }

    var isOpen: Bool { panel != nil }

    var keepsOnTop: Bool { model?.settings.scratchpadKeepOnTop ?? true }

    #if DEBUG
    var panelWindow: NSWindow? { panel }
    #endif

    func toggle() {
        if panel == nil {
            open()
        } else {
            close()
        }
    }

    func toggleKeepOnTop() {
        model?.settings.scratchpadKeepOnTop.toggle()
        applyKeepOnTop()
    }

    func applyKeepOnTop() {
        panel?.level = keepsOnTop ? .floating : .normal
    }

    func toggleRecording() {
        model?.toggleScratchpadDictation()
    }

    /// A Record and Copy take's text: it goes on a line of its own at the end, and onto the clipboard.
    func receiveTake(_ take: String) {
        text = text.isEmpty || text.hasSuffix("\n") ? text + take : text + "\n" + take
        copy(take)
        isRecording = false
    }

    func saveToHistory() {
        guard model?.saveScratchpadToHistory(text) != nil else { return }
        justSaved = true
        savedTask?.cancel()
        savedTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { self?.justSaved = false }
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
        copy(text)
    }

    private func copy(_ copied: String) {
        pasteboard.clearContents()
        pasteboard.setString(copied, forType: .string)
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
            autosaveName: autosaveName
        )
        p.minSize = NSSize(width: 300, height: 200)
        p.titleVisibility = .visible
        p.level = keepsOnTop ? .floating : .normal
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

/// A take's text that stays in Parola: it touches no other app, so a test's capturing inserter never stands in for it.
struct InAppTextInserter: TextInserter {
    let land: @MainActor @Sendable (String) -> Void

    func insert(_ text: String) async throws {
        await land(text)
    }
}
