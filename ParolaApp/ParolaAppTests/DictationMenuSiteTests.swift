import AppKit
import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

private let safari = "com.apple.Safari"
private let gmail = URL(string: "https://mail.google.com/mail/u/0/")

private func promptID(_ preset: String) -> String {
    DictationModePreset.builtIns.first { $0.name == preset }?.promptID?.uuidString ?? ""
}

@MainActor
private func makeSiteModel(_ name: String, siteLanguage: String? = nil) -> AppModel {
    let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(name))
    let rules = [safari: [DictationWorkflow(promptID: promptID("Email"), language: siteLanguage, urlPattern: "mail.google.com")]]
    model.settings.dictationPerAppOverridesJSON = String(decoding: DictationWorkflowMap.encode(rules), as: UTF8.self)
    model.settings.dictationModelRaw = "openai_whisper-large-v3_turbo"
    model.settings.selectedLanguage = "en"
    return model
}

@MainActor
private func titles(_ menu: NSMenu) -> [String] {
    menu.items.map { item in
        if item.isSeparatorItem { return "—" }
        if item.isSectionHeader { return "# " + item.title }
        if !item.isEnabled { return "(" + (item.state == .on ? "✓ " : "") + item.title + ")" }
        return (item.state == .on ? "✓ " : "") + item.title
    }
}

@MainActor
private func menu(_ model: AppModel, for app: DictationMenuApp?) -> NSMenu {
    DictationMenu.menu(model.dictationMenuContent(for: app), target: DictationMenuActions(model: model, app: app))
}

@MainActor
@Suite("Dictation menu on a site with its own rule")
struct DictationMenuSiteRuleTests {
    private let onGmail = DictationMenuApp(bundleID: safari, name: "Safari", url: gmail)

    @Test("on a site whose rule is in force, the menu shows that rule's style and names the site")
    func siteRuleInForce() {
        let model = makeSiteModel("dictation-site-in-force")
        let items = titles(menu(model, for: onGmail))
        #expect(items[1] == "(Clean-up: Email, with Apple Intelligence)")
        #expect(items[3] == "# Style on mail.google.com")
        #expect(items.contains("✓ Email"))
        #expect(items.contains("✓ Spoken Punctuation"))
        #expect(!items.contains("(Sites with their own rule keep it)"))
    }

    @Test("a pick on a site edits that rule's style only")
    func pickOnSite() throws {
        let model = makeSiteModel("dictation-site-pick", siteLanguage: "it")
        let actions = DictationMenuActions(model: model, app: onGmail)
        let built = DictationMenu.menu(model.dictationMenuContent(for: onGmail), target: actions)
        let note = try #require(built.items.firstIndex { $0.title == "Note" })
        built.performActionForItem(at: note)

        let rule = model.urlDictationRules(for: safari).first
        #expect(rule?.promptID == promptID("Note"))
        #expect(rule?.urlPattern == "mail.google.com")
        #expect(rule?.language == "it")
        #expect(model.dictationOverridePromptID(for: safari) == "")
        #expect(model.dictationStyleID(for: onGmail) == promptID("Note"))
        #expect(model.dictationStyleID(for: DictationMenuApp(bundleID: safari, name: "Safari", url: URL(string: "https://example.com"))) == DictationModePreset.voiceID)
    }

    @Test("without the page in front, the menu shows the app's rule and says sites keep theirs")
    func noURLRoute() {
        let model = makeSiteModel("dictation-site-no-url")
        let items = titles(menu(model, for: DictationMenuApp(bundleID: safari, name: "Safari")))
        #expect(Array(items[3...6]) == ["# Style in Safari", "(Sites with their own rule keep it)", "Fits the app", "✓ Voice"])
    }

    @Test("with no language the commands can't run, so Spoken Punctuation is off and disabled; a site's language turns it back on")
    func unknownLanguage() {
        let model = makeSiteModel("dictation-site-language", siteLanguage: "it")
        model.settings.selectedLanguage = nil
        model.settings.dictationSpokenPunctuation = true
        #expect(titles(menu(model, for: nil)).contains("(Spoken Punctuation)"))
        #expect(titles(menu(model, for: onGmail)).contains("✓ Spoken Punctuation"))
    }

    @Test("the overlay reads the page in front before it opens the menu for a browser with site rules", .timeLimit(.minutes(1)))
    func overlayReadsThePage() async {
        let model = makeSiteModel("dictation-site-overlay")
        let presenter = ClosingPresenter()
        let controller = DictationController()
        controller.appModel = model
        controller.menuPresenter = presenter
        controller.menuApp = { DictationMenuApp(bundleID: safari, name: "Safari") }
        controller.menuURL = { _ in gmail }

        controller.showMenu(at: .zero)
        await waitUntil { presenter.presented.count == 1 }

        let header = presenter.presented.first?.items.first { $0.isSectionHeader }?.title
        #expect(header == "Style on mail.google.com")
        presenter.close()
    }
}

/// Holds the menu open as tracking would; `dismiss` closes it at once, after a delay, or never.
@MainActor
private final class ClosingPresenter: DictationMenuPresenting {
    enum Closing { case atOnce, after(Duration), never }
    var closing = Closing.atOnce
    var presented: [NSMenu] = []
    private var closers: [@MainActor () -> Void] = []
    let log: OSAllocatedUnfairLock<[String]>

    init(log: OSAllocatedUnfairLock<[String]> = .init(initialState: [])) {
        self.log = log
    }

    func present(_ menu: NSMenu, at screenPoint: NSPoint, closed: @escaping @MainActor () -> Void) {
        presented.append(menu)
        closers.append(closed)
        log.withLock { $0.append("menu open") }
    }

    func dismiss(_ menu: NSMenu) {
        switch closing {
        case .atOnce:
            log.withLock { $0.append("menu closed") }
            close()
        case .after(let delay):
            Task { @MainActor in
                try? await Task.sleep(for: delay)
                self.log.withLock { $0.append("menu closed") }
                self.close()
            }
        case .never:
            log.withLock { $0.append("menu stuck") }
        }
    }

    func close() {
        let pending = closers
        closers = []
        pending.forEach { $0() }
    }
}

@MainActor
private final class FakeStatusMenu: DictationOpenMenuClosing {
    var hasOpenMenu = true
    let log: OSAllocatedUnfairLock<[String]>
    init(log: OSAllocatedUnfairLock<[String]>) { self.log = log }

    func cancelOpenMenu() {
        log.withLock { $0.append("status menu closed") }
        hasOpenMenu = false
    }
}

private struct LogInserter: TextInserter {
    let log: OSAllocatedUnfairLock<[String]>
    func insert(_ text: String) async throws { log.withLock { $0.append("insert \(text)") } }
}

private final class SilentHotkey: HotkeyMonitor {
    func start(handler: @escaping @Sendable (HotkeyEvent) -> Void) async {}
    func stop() async {}
}

private actor SaysHello: DictationRecorder {
    func start() async throws {}
    func stopAndTranscribe() async throws -> String { "hello" }
    func stopAndDiscard() async {}
}

private struct Unchanged: TextPostProcessor {
    func process(_ text: String) async -> String { text }
}

@MainActor
@Suite("Dictation menus closed before text goes in", .serialized)
struct DictationMenuCloseTests {
    // The controller holds its model weakly, as the app's does, so the test keeps it.
    private let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("dictation-close"))

    private func makeController(presenter: ClosingPresenter, log: OSAllocatedUnfairLock<[String]>) -> DictationController {
        model.settings.dictationPerAppOverridesJSON = "{}"
        let controller = DictationController()
        controller.appModel = model
        controller.indicatorStyle = .overlay
        controller.menuPresenter = presenter
        controller.menuApp = { DictationMenuApp(bundleID: "com.apple.mail", name: "Mail") }
        controller.hotkeyFactory = { _, _ in SilentHotkey() }
        controller.recorderFactory = { _ in SaysHello() }
        controller.inserterFactory = { LogInserter(log: log) }
        return controller
    }

    private func start(_ controller: DictationController) {
        controller.start(configuration: DictationController.Configuration(
            pipeline: DictationPipelineConfiguration(modelName: "openai_whisper-tiny", streamingEnabled: false, postProcessor: Unchanged()),
            hotkeyKeyCode: 96,
            mode: .pushToTalk
        ))
    }

    @Test("a menu that takes a moment to close is waited for, then the text goes in", .timeLimit(.minutes(1)))
    func closesInTime() async {
        let log = OSAllocatedUnfairLock<[String]>(initialState: [])
        let presenter = ClosingPresenter(log: log)
        presenter.closing = .after(.milliseconds(100))
        let controller = makeController(presenter: presenter, log: log)
        controller.menuCloseWait = .seconds(30)
        start(controller)
        defer { controller.stop() }

        controller.simulatePress()
        await waitUntil { controller.state == .listening }
        controller.showMenu(at: .zero)
        controller.simulateRelease()
        await waitUntil { log.withLock { $0.contains("insert hello") } }

        #expect(log.withLock { $0 } == ["menu open", "menu closed", "insert hello"])
    }

    @Test("a menu that won't close keeps the text on the clipboard, never typed into the menu", .timeLimit(.minutes(1)))
    func neverCloses() async {
        let log = OSAllocatedUnfairLock<[String]>(initialState: [])
        let presenter = ClosingPresenter(log: log)
        presenter.closing = .never
        let controller = makeController(presenter: presenter, log: log)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        controller.menuClipboard = pasteboard.name
        controller.menuCloseWait = .milliseconds(200)
        start(controller)
        defer { controller.stop() }

        controller.simulatePress()
        await waitUntil { controller.state == .listening }
        controller.showMenu(at: .zero)
        controller.simulateRelease()
        let copied = TextInsertionError.menuOpen.errorDescription ?? ""
        await waitUntil { controller.state == .failed(copied) }

        #expect(log.withLock { $0 } == ["menu open", "menu stuck"])
        #expect(pasteboard.string(forType: .string) == "hello")
        #expect(TextInsertionError.leavesTextOnClipboard(copied))
        presenter.close()
    }

    @Test("an open menu bar menu is closed before the text goes in", .timeLimit(.minutes(1)))
    func statusMenuCloses() async {
        let log = OSAllocatedUnfairLock<[String]>(initialState: [])
        let presenter = ClosingPresenter(log: log)
        let controller = makeController(presenter: presenter, log: log)
        let statusMenu = FakeStatusMenu(log: log)
        controller.otherMenus = statusMenu
        start(controller)
        defer { controller.stop() }

        controller.simulatePress()
        await waitUntil { controller.state == .listening }
        controller.simulateRelease()
        await waitUntil { log.withLock { $0.contains("insert hello") } }

        #expect(log.withLock { $0 } == ["status menu closed", "insert hello"])
    }

    @Test("with no menu open the text goes straight in")
    func noMenuNoWait() async {
        let log = OSAllocatedUnfairLock<[String]>(initialState: [])
        let controller = makeController(presenter: ClosingPresenter(log: log), log: log)
        let yielded = OSAllocatedUnfairLock(initialState: false)
        // Runs only if closeMenu gives up the main actor, which any wait in it would.
        Task { @MainActor in yielded.withLock { $0 = true } }
        let closed = await controller.closeMenu()
        let gaveUpTheActor = yielded.withLock { $0 }
        #expect(closed)
        #expect(!gaveUpTheActor)
    }
}

@MainActor
@Suite("Dictation overlay style pill")
struct DictationStylePillTests {
    @Test("the pill names the style in force for the app in front, and a pick shows from the next take")
    func pillFollowsTheTarget() {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("dictation-pill"))
        model.settings.dictationPerAppOverridesJSON = "{}"
        model.settings.dictationCleanupPromptID = promptID("Email")
        model.setDictationOverridePromptID(promptID("Note"), for: "com.apple.mail")
        let controller = DictationController()
        controller.appModel = model
        controller.indicatorStyle = .overlay
        controller.menuApp = { DictationMenuApp(bundleID: "com.apple.mail", name: "Mail") }
        defer { controller.stop() }

        controller.handleStateChange(.listening, generation: controller.coordinatorGeneration)
        #expect(controller.styleName == "Note")

        model.setDictationStyle(promptID("Code"), for: DictationMenuApp(bundleID: "com.apple.mail", name: "Mail"))
        #expect(controller.styleName == "Note")

        controller.handleStateChange(.idle, generation: controller.coordinatorGeneration)
        controller.handleStateChange(.listening, generation: controller.coordinatorGeneration)
        #expect(controller.styleName == "Code")
    }

    @Test("one of the user's prompts as the default style still has a pill")
    func userPromptPill() {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("dictation-pill-prompt"))
        model.settings.dictationPerAppOverridesJSON = "{}"
        let pirate = Prompt(name: "Pirate", instructions: "arr")
        model.cachedDictationUserPrompts = [pirate]
        model.settings.dictationCleanupPromptID = pirate.id.uuidString
        let controller = DictationController()
        controller.appModel = model
        controller.indicatorStyle = .overlay
        controller.menuApp = { nil }
        defer { controller.stop() }

        controller.handleStateChange(.listening, generation: controller.coordinatorGeneration)
        #expect(controller.styleName == "Pirate")
        #expect(model.dictationStyleName(id: model.dictationStyleID(for: nil)) == "Pirate")
    }

    private func click(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = [], on window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: NSPoint(x: 5, y: 5), modifierFlags: flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }

    @Test("the click that opens the HUD's menu doesn't count as other input for a lone-modifier hold")
    func menuClickIsNotOtherInput() throws {
        let panel = FloatingPanel(kind: .hud, contentRect: NSRect(x: 0, y: 0, width: 200, height: 44))
        let plain = FloatingPanel(kind: .hud, contentRect: NSRect(x: 0, y: 0, width: 200, height: 44))
        panel.onSecondaryClick = { _ in }
        let right = try click(.rightMouseDown, on: panel)
        let control = try click(.leftMouseDown, .control, on: panel)
        let left = try click(.leftMouseDown, on: panel)
        let elsewhere = try click(.rightMouseDown, on: plain)
        #expect(NSEventLoneModifierSource.opensDictationMenu(right))
        #expect(NSEventLoneModifierSource.opensDictationMenu(control))
        #expect(!NSEventLoneModifierSource.opensDictationMenu(left))
        #expect(!NSEventLoneModifierSource.opensDictationMenu(elsewhere))
    }
}
