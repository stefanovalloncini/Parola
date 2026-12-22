import SwiftUI
import UIKit

@MainActor
@Observable
final class KeyboardState {
    enum Status {
        case needsAccess, idle, opening, listening, working
        case pending(String)
        case failure(String)
    }

    var status = Status.idle
    var showsGlobe = true
    /// Set while Parola waits in the background between dictations.
    var sessionEndsAt: Date?
}

final class KeyboardViewController: UIInputViewController {
    private let state = KeyboardState()
    private let store = DictationStore()
    private var listener: DictationSignalListener?
    private var pollTask: Task<Void, Never>?
    private var fallbackTask: Task<Void, Never>?
    private var deliveredIDs: Set<String> = []
    private var isVisible = false

    override func viewDidLoad() {
        super.viewDidLoad()
        let view = KeyboardView(
            state: state,
            onMic: { [weak self] in self?.micTapped() },
            onStop: { [weak self] in self?.stopTapped() },
            onCancel: { [weak self] in self?.cancelRequest() },
            onInsertPending: { [weak self] in self?.insertPending() },
            onEndSession: { [weak self] in self?.endSession() },
            inputModeTarget: self,
            onReturn: { [weak self] in self?.textDocumentProxy.insertText("\n") },
            onDelete: { [weak self] in self?.textDocumentProxy.deleteBackward() },
            canRepeatDelete: { [weak self] in !(self?.textDocumentProxy.documentContextBeforeInput ?? "").isEmpty }
        )
        let host = UIHostingController(rootView: view)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear
        addChild(host)
        self.view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: self.view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
            host.view.heightAnchor.constraint(equalToConstant: 260),
        ])
        host.didMove(toParent: self)
        refresh()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        state.showsGlobe = needsInputModeSwitchKey
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if hasFullAccess, listener == nil {
            listener = DictationSignalListener { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
        refresh()
        // Set after the refresh: the field may not take text until the keyboard is up, so a waiting one goes in on the first poll.
        isVisible = true
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                self?.refresh()
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isVisible = false
        listener = nil
        pollTask?.cancel()
        pollTask = nil
        fallbackTask?.cancel()
        guard hasFullAccess, case .listening = state.status, store.readRequest().id != nil else { return }
        requestStop()
    }

    private var document: String { textDocumentProxy.documentIdentifier.uuidString }

    private func micTapped() {
        guard hasFullAccess else {
            state.status = .needsAccess
            return
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let now = Date()
        let session = store.readState()
        let running = DictationHandshake.isAlive(session, now: now)
        if running, session.phase == .listening {
            requestStop()
            return
        }
        if running, session.phase == .working { return }
        startRequest(inSession: running)
    }

    /// In a session the app hears a Darwin signal and records from the background; without one the keyboard opens Parola.
    private func startRequest(inSession running: Bool) {
        let id = UUID().uuidString
        let document = document
        store.updateRequest { DictationHandshake.request(&$0, id: id, document: document, now: Date()) }
        state.status = .opening
        state.sessionEndsAt = nil
        if running {
            DictationSignal.start.post()
            fallbackTask?.cancel()
            fallbackTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled, let self else { return }
                refresh()
                guard store.readRequest().id == id else { return }
                let current = store.readState()
                guard !(DictationHandshake.isAlive(current, now: Date()) && current.phase != .ready) else { return }
                openContainingApp()
            }
        } else {
            openContainingApp()
        }
    }

    private func endSession() {
        let session = store.readState().session
        store.updateRequest { $0.endSession = session }
        DictationSignal.end.post()
        state.sessionEndsAt = nil
    }

    private func stopTapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        requestStop()
    }

    private func requestStop() {
        let utterance = store.readState().utterance
        store.updateRequest { $0.stopFor = utterance }
        DictationSignal.stop.post()
    }

    private func deliver(_ text: String, for id: String?) {
        if let id, deliveredIDs.insert(id).inserted { insert(text) }
        store.updateRequest { DictationHandshake.markDelivered(&$0) }
    }

    private func cancelRequest() {
        store.updateRequest { DictationHandshake.cancel(&$0) }
        refresh()
    }

    private func insertPending() {
        guard case .pending(let text) = state.status else { return }
        deliver(text, for: store.readRequest().id)
        refresh()
    }

    private func insert(_ text: String) {
        guard !text.isEmpty else { return }
        let before = textDocumentProxy.documentContextBeforeInput
        let needsSpace = before?.last.map { !$0.isWhitespace } ?? false
        textDocumentProxy.insertText(needsSpace && !(text.first?.isWhitespace ?? true) ? " " + text : text)
    }

    private func refresh() {
        guard hasFullAccess else {
            state.status = .needsAccess
            return
        }
        let now = Date()
        let request = store.readRequest()
        let session = store.readState()
        switch DictationHandshake.delivery(request: request, state: session, document: document, now: now) {
        case .insert(let text) where isVisible:
            deliver(text, for: request.id)
        case .pending(let text):
            state.status = .pending(text)
            return
        case .failure(let message):
            state.status = .failure(message)
            return
        case .reopen where isVisible:
            store.updateRequest { DictationHandshake.markDelivered(&$0) }
            if DictationHandshake.isFresh(request, now: now) {
                startRequest(inSession: false)
                return
            }
        case .insert, .reopen, .nothing:
            break
        }
        let running = DictationHandshake.isAlive(session, now: now)
        state.sessionEndsAt = DictationHandshake.isWaiting(session, now: now) ? session.endsAt : nil
        switch session.phase {
        case .listening where running: state.status = .listening
        case .working where running: state.status = .working
        default:
            let current = store.readRequest()
            state.status = DictationHandshake.isFresh(current, now: now) && current.delivered != current.id ? .opening : .idle
        }
    }

    /// A keyboard has no public way to open its app; this walks the responder chain to UIApplication.
    private func openContainingApp() {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        typealias Open = @convention(c) (AnyObject, Selector, URL, [UIApplication.OpenExternalURLOptionsKey: Any], ((Bool) -> Void)?) -> Void
        var responder: UIResponder? = self
        while let current = responder {
            if current.responds(to: selector) {
                let open = unsafeBitCast(current.method(for: selector), to: Open.self)
                open(current, selector, DictationShared.url, [:], nil)
                return
            }
            responder = current.next
        }
        store.updateRequest { DictationHandshake.cancel(&$0) }
        state.status = .failure(String(localized: "Open Parola to dictate."))
    }
}
