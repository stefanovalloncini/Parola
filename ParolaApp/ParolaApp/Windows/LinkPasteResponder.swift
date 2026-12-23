import AppKit
import SwiftUI

/// ⌘V in the main window when nothing focused takes the paste itself: links on the clipboard open the link sheet.
final class LinkPasteResponder: NSResponder, NSUserInterfaceValidations {
    private weak var model: AppModel?
    private weak var window: NSWindow?
    /// Weak where AppKit's own is unowned: a controller that goes first must not leave this pointing at it.
    private weak var following: NSResponder?

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var nextResponder: NSResponder? {
        get { following }
        set {
            following = newValue
            super.nextResponder = newValue
        }
    }

    /// Offered where the link sheet can open, judged by the kinds of data on offer: reading the data outside a paste can make macOS ask.
    static func offersPaste(for model: AppModel, windowIsKey: Bool, windowHasSheet: Bool) -> Bool {
        guard windowIsKey, !windowHasSheet, model.features.isEnabled(.youtube), !model.introduction.isPresented,
              !model.recordingActive else {
            return false
        }
        switch model.transcriptRoutePhase {
        case .idle, .ready, .failed: return PastedLink.mayHoldLink(on: model.linkPasteboard)
        default: return false
        }
    }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard item.action == #selector(paste(_:)), let model, let window else { return false }
        return Self.offersPaste(for: model, windowIsKey: window.isKeyWindow, windowHasSheet: window.attachedSheet != nil)
    }

    @objc func paste(_ sender: Any?) {
        guard let model else { return }
        let links = PastedLink.links(on: model.linkPasteboard)
        guard !links.isEmpty else { return }
        model.openLinkSheet(links: links)
    }

    /// Right after the window, so a text field or anything else focused that pastes on its own is asked first.
    func attach(to window: NSWindow) {
        self.window = window
        var responder = window.nextResponder
        while let current = responder {
            if current === self { return }
            responder = current.nextResponder
        }
        nextResponder = window.nextResponder
        window.nextResponder = self
    }

    func detach(from window: NSWindow) {
        var previous: NSResponder = window
        while let current = previous.nextResponder {
            if current === self {
                previous.nextResponder = nextResponder
                break
            }
            previous = current
        }
        nextResponder = nil
        if self.window === window { self.window = nil }
    }
}

/// Keeps a `LinkPasteResponder` in the chain of the window this content sits in, for as long as it sits there.
struct LinkPasteInstaller: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> NSView {
        InstallingView(responder: LinkPasteResponder(model: model))
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class InstallingView: NSView {
        /// AppKit doesn't retain a next responder, so the view holds the one it puts in the chain.
        private let responder: LinkPasteResponder
        private var keyObserver: (any NSObjectProtocol)?

        init(responder: LinkPasteResponder) {
            self.responder = responder
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        isolated deinit {
            if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            guard let window, window !== newWindow else { return }
            stopWatching()
            responder.detach(from: window)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            responder.attach(to: window)
            stopWatching()
            // Whatever sets the window's next responder drops this one; becoming key puts it back before ⌘V needs it.
            keyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
            ) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, let window else { return }
                    self.responder.attach(to: window)
                }
            }
        }

        private func stopWatching() {
            if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
            keyObserver = nil
        }
    }
}
