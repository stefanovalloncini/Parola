import AppKit
import Foundation

/// The question a program on the bridge raises before it records or uses a file, and a link before it records, as a sheet on a Parola window or, with none to hang it on, an app-modal alert.
@MainActor
final class AutomationConsentAlert {
    private static let pathLimit = 120
    private static let holdOnAllow: Duration = .seconds(1)

    private let alert: NSAlert
    private let answer: @MainActor (AutomationConsent.Answer) -> Void
    private var finished = false
    private var sheetWindow: NSWindow?
    private var presentation: Task<Void, Never>?
    private var modalIsRunning = false
    private var hold: Task<Void, Never>?

    init(reason: AutomationConsent.Reason, answer: @escaping @MainActor (AutomationConsent.Answer) -> Void) {
        self.answer = answer
        alert = NSAlert()
        alert.messageText = Self.title(for: reason)
        alert.informativeText = Self.body(for: reason)
        alert.addButton(withTitle: String(localized: "Don't Allow"))
        alert.addButton(withTitle: String(localized: "Allow Until Quit"))
    }

    /// A test-mode launch never activates Parola and never runs an app-modal alert, so one with no window to hang the sheet on leaves the question standing without an alert.
    func show(for model: AppModel) {
        guard !showSheet(for: model), model.mode == .normal else { return }
        // Inside a main-actor job the modal loop would hold up the one that switches Allow on; a cold launch may also have its window by the next turn.
        MainRunLoopTurn.perform { [self] in
            guard !finished, !showSheet(for: model) else { return }
            NSApp.activate(ignoringOtherApps: true)
            holdAllowButton(clock: model.clock)
            modalIsRunning = true
            let response = alert.runModal()
            modalIsRunning = false
            finish(response)
        }
    }

    private func showSheet(for model: AppModel) -> Bool {
        let hosts = TakeRemote.questionHosts(for: model)
        guard let window = hosts.main ?? hosts.other else { return false }
        if model.mode == .normal { NSApp.activate(ignoringOtherApps: true) }
        sheetWindow = window
        holdAllowButton(clock: model.clock)
        presentation = Task { [self] in
            finish(await alert.beginSheetModal(for: window))
        }
        return true
    }

    func close() {
        guard !finished else { return }
        finished = true
        hold?.cancel()
        presentation?.cancel()
        if let sheet = sheetWindow, alert.window.sheetParent === sheet {
            sheet.endSheet(alert.window)
        } else if modalIsRunning {
            NSApp.abortModal()
        }
    }

    private func finish(_ response: NSApplication.ModalResponse) {
        guard !finished else { return }
        finished = true
        hold?.cancel()
        answer(response == .alertSecondButtonReturn ? .allow : .deny)
    }

    /// A click aimed at another window can land on this one while Parola comes forward, so Allow Until Quit stays off for its first second.
    private func holdAllowButton(clock: any Clock<Duration>) {
        guard alert.buttons.count > 1 else { return }
        let allow = alert.buttons[1]
        allow.isEnabled = false
        hold = Task { [weak allow] in
            try? await Task.sleep(for: Self.holdOnAllow, clock: clock)
            guard !Task.isCancelled else { return }
            allow?.isEnabled = true
        }
    }

    private static func title(for reason: AutomationConsent.Reason) -> String {
        if case .link = reason { return String(localized: "Allow links to start recording?") }
        return String(localized: "Allow automation to record and use files?")
    }

    private static func body(for reason: AutomationConsent.Reason) -> String {
        let what: String
        switch reason {
        case .audio:
            what = String(localized: "A program using Parola's automation bridge wants to record audio.")
        case .captions:
            what = String(localized: "A program using Parola's automation bridge wants to read your live captions.")
        case .file(let path):
            what = String(localized: "A program using Parola's automation bridge wants to use “\(displayed(path))”.")
        case .service(let host):
            what = String(localized: "A program using Parola's automation bridge wants to send your audio or transcripts to “\(displayed(host))”.")
        case .ahead:
            what = String(localized: "A program using Parola's automation bridge wants to record audio and use files.")
        case .link(.record):
            what = String(localized: "A link from a web page or another app wants to record your microphone.")
        case .link(.meeting):
            what = String(localized: "A link from a web page or another app wants to record a meeting: your Mac's audio and your microphone.")
        case .link(.dictate):
            what = String(localized: "A link from a web page or another app wants to start dictation.")
        }
        return "\(what)\n\n\(consequence(for: reason))"
    }

    private static func consequence(for reason: AutomationConsent.Reason) -> String {
        guard case .link(let action) = reason else {
            return String(localized: "If you allow it, programs using the bridge can record audio, open or save files and change your AI services and Send To list until you quit Parola.")
        }
        let links = String(localized: "If you allow it, links can start recordings and dictation until you quit Parola.")
        guard action == .dictate else { return links }
        return links + " " + String(localized: "Nothing starts this time. Click where the text should go, then open the link again.")
    }

    /// The caller writes the path, so it shows as one line: a line break or a format character can't add text of its own to the question.
    private static func displayed(_ path: String) -> String {
        let flat = path.components(separatedBy: CharacterSet.controlCharacters.union(.newlines)).joined(separator: " ")
        guard flat.count > pathLimit else { return flat }
        let kept = pathLimit - 1
        let head = kept / 2
        return "\(flat.prefix(head))…\(flat.suffix(kept - head))"
    }
}
