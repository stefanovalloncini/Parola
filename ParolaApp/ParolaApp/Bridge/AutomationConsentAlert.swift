import AppKit
import Foundation

/// The question a program on the bridge raises before it records, uses a file or deletes for good, and a link before it records, as a sheet on a Parola window or, with none to hang it on, an app-modal alert.
@MainActor
final class AutomationConsentAlert {
    private static let pathLimit = 120
    private static let addressLimit = 500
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
        switch reason {
        case .link: String(localized: "Allow links to start recording?")
        case .service, .address: String(localized: "Allow automation to reach new places online?")
        case .deletion: String(localized: "Allow automation to delete for good?")
        case .audio, .captions, .file, .ahead: String(localized: "Allow automation to record and use files?")
        }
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
        case .address(let address):
            let host = URL(string: address)?.host() ?? address
            what = String(localized: "A program using Parola's automation bridge wants to open this link on “\(displayed(host))”. An address can carry text from your transcripts.")
                + "\n\n" + displayed(address, upTo: addressLimit)
        case .deletion(.recording(let title)):
            what = String(localized: "A program using Parola's automation bridge wants to delete “\(displayed(title))” for good, with its audio and its transcript.")
        case .deletion(.audio(let title)):
            what = String(localized: "A program using Parola's automation bridge wants to delete the audio of “\(displayed(title))” for good. The transcript stays.")
        case .deletion(.dictations):
            what = String(localized: "A program using Parola's automation bridge wants to change a setting that deletes dictations from History.")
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
        let action: AutomationConsent.LinkAction
        switch reason {
        case .link(let asked): action = asked
        case .service, .address:
            return String(localized: "If you allow it, programs using the bridge can open any link and change where your transcripts go until you quit Parola.")
        case .deletion:
            return String(localized: "If you allow it, programs using the bridge can delete recordings, audio and dictations until you quit Parola. Nothing brings them back.")
        case .audio, .captions, .file, .ahead:
            return String(localized: "If you allow it, programs using the bridge can record audio and open or save files until you quit Parola.")
        }
        let links = String(localized: "If you allow it, links can start recordings and dictation until you quit Parola.")
        guard action == .dictate else { return links }
        return links + " " + String(localized: "Nothing starts this time. Click where the text should go, then open the link again.")
    }

    /// The caller writes the path, so it shows as one line: a line break or a format character can't add text of its own to the question.
    private static func displayed(_ path: String, upTo limit: Int = pathLimit) -> String {
        let flat = path.components(separatedBy: CharacterSet.controlCharacters.union(.newlines)).joined(separator: " ")
        guard flat.count > limit else { return flat }
        let kept = limit - 1
        let head = kept / 2
        return "\(flat.prefix(head))…\(flat.suffix(kept - head))"
    }
}
