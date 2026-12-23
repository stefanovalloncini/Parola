import AppKit
import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
private func makeMenuModel(_ name: String) -> AppModel {
    let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(name))
    model.settings.dictationPerAppOverridesJSON = "{}"
    model.settings.dictationModelRaw = "openai_whisper-large-v3_turbo"
    model.settings.selectedLanguage = "en"
    return model
}

private func presetPromptID(_ name: String) -> String {
    DictationModePreset.builtIns.first { $0.name == name }?.promptID?.uuidString ?? ""
}

/// The bound take's clean-up prompt, nil on Voice.
private func stylePrompt(_ configuration: DictationPipelineConfiguration, for target: DictationTarget) -> Prompt? {
    let processor = configuration.bind?(target).postProcessor
    let prompt = (processor as? PromptDictationProcessor)
        ?? (processor as? CompositePostProcessor)?.processors.compactMap { $0 as? PromptDictationProcessor }.first
    return prompt?.stylePrompt(for: target)
}

@MainActor
@Suite("Dictation menu content")
struct DictationMenuContentTests {
    private let mail = DictationMenuApp(bundleID: "com.apple.mail", name: "Mail")

    private func titles(_ model: AppModel, for app: DictationMenuApp?) -> [String] {
        let actions = DictationMenuActions(model: model, app: app)
        return DictationMenu.menu(model.dictationMenuContent(for: app), target: actions).items.map { item in
            if item.isSeparatorItem { return "—" }
            if item.isSectionHeader { return "# " + item.title }
            if !item.isEnabled { return "(" + item.title + ")" }
            return (item.state == .on ? "✓ " : "") + item.title
        }
    }

    private var modelLine: String {
        "(Model: \(ModelCatalog.variant(id: "openai_whisper-large-v3_turbo")?.displayName ?? ""), on this Mac)"
    }

    private func styles(checking checked: String, fits: String = "Fits the app: Email") -> [String] {
        [fits, "Voice", "Message", "Email", "Note", "Code"].map { $0 == checked ? "✓ " + $0 : $0 }
    }

    private let switchesAndSettings = ["—", "✓ Words", "Spoken Punctuation", "Use On-Screen Text", "—", "Apply Prompt to Selection", "—", "Dictation Settings…"]

    @Test("a plain Voice style says no clean-up runs, and its spoken punctuation is off")
    func voiceStyle() {
        let model = makeMenuModel("dictation-menu-voice")
        #expect(titles(model, for: mail) == [modelLine, "(No clean-up)", "—", "# Style in Mail"] + styles(checking: "Voice") + switchesAndSettings)
    }

    @Test("Email picked for an app before it had a prompt of its own stays Email there, and a selection is offered Professional tone")
    func savedEmailStays() {
        let model = makeMenuModel("dictation-menu-saved-email")
        let saved = "00000000-0000-0000-0000-000000000004"
        model.setDictationOverridePromptID(saved, for: mail.bundleID)
        #expect(model.dictationStyleID(for: mail) == saved)
        #expect(model.dictationStyleName(id: saved) == "Email")
        #expect(model.dictationPrompt(id: saved) == .email)
        #expect(model.dictationMenuContent(for: mail).selectionPrompts.first { $0.id == saved }?.title == "Professional tone")
    }

    @Test("a clean-up style on this Mac names Apple Intelligence, with spoken punctuation on")
    func onDeviceCleanup() {
        let model = makeMenuModel("dictation-menu-on-device")
        model.settings.dictationCleanupPromptID = presetPromptID("Email")
        model.settings.dictationContextScreen = true
        #expect(titles(model, for: mail) == [modelLine, "(Clean-up: Email, with Apple Intelligence)", "—", "# Style in Mail"]
            + styles(checking: "Email")
            + ["—", "✓ Words", "✓ Spoken Punctuation", "✓ Use On-Screen Text", "—", "Apply Prompt to Selection", "—", "Dictation Settings…"])
    }

    @Test("a clean-up style on a service names the service as the user called it")
    func namedService() {
        let model = makeMenuModel("dictation-menu-service")
        model.settings.dictationCleanupPromptID = presetPromptID("Message")
        let service = AIServiceConfig(kind: .openAI, name: "Team Server", model: "gpt-4o-mini")
        model.setAIServices([service])
        model.setLanguageModel(service.choice, for: .dictationCleanup)
        model.acknowledgeRemoteAI()
        #expect(titles(model, for: mail)[1] == "(Clean-up: Message, with Team Server)")
    }

    @Test("an app with its own rule shows that style checked, the user's prompts after the styles")
    func appRule() {
        let model = makeMenuModel("dictation-menu-app-rule")
        model.settings.dictationCleanupPromptID = presetPromptID("Email")
        model.setDictationOverridePromptID(presetPromptID("Note"), for: mail.bundleID)
        let pirate = Prompt(name: "Pirate", instructions: "arr")
        model.cachedDictationUserPrompts = [pirate]

        #expect(titles(model, for: mail) == [modelLine, "(Clean-up: Note, with Apple Intelligence)", "—", "# Style in Mail"]
            + styles(checking: "Note") + ["—", "Pirate"]
            + ["—", "✓ Words", "✓ Spoken Punctuation", "Use On-Screen Text", "—", "Apply Prompt to Selection", "—", "Dictation Settings…"])

        model.setDictationOverridePromptID(pirate.id.uuidString, for: mail.bundleID)
        #expect(titles(model, for: mail)[1] == "(Clean-up: Pirate, with Apple Intelligence)")
        #expect(titles(model, for: mail).contains("✓ Pirate"))
    }

    @Test("with no app in front, the menu shows and sets the default style")
    func noAppContext() {
        let model = makeMenuModel("dictation-menu-no-app")
        model.settings.dictationCleanupPromptID = presetPromptID("Code")
        model.setDictationOverridePromptID(presetPromptID("Note"), for: mail.bundleID)
        #expect(titles(model, for: nil) == [modelLine, "(Clean-up: Code, with Apple Intelligence)", "—", "# Default Style"]
            + styles(checking: "Code", fits: "Fits the app")
            + ["—", "✓ Words", "✓ Spoken Punctuation", "Use On-Screen Text", "—", "Apply Prompt to Selection", "—", "Dictation Settings…"])
    }

    @Test("Fits the app names the style it comes to; an app's own style wins, and with no model it is Voice")
    func fitsTheApp() {
        let model = makeMenuModel("dictation-menu-fits")
        model.settings.dictationCleanupPromptID = DictationModePreset.fitsAppID
        #expect(titles(model, for: mail)[1] == "(Clean-up: Email, with Apple Intelligence)")
        #expect(titles(model, for: mail).contains("✓ Fits the app: Email"))
        let unknown = DictationMenuApp(bundleID: "com.example.Unknown", name: "Unknown")
        #expect(titles(model, for: unknown).contains("✓ Fits the app: Voice"))
        let browser = DictationMenuApp(bundleID: "com.apple.Safari", name: "Safari")
        #expect(titles(model, for: browser).contains("(The page in front decides)"))

        model.setDictationOverridePromptID(presetPromptID("Note"), for: mail.bundleID)
        #expect(model.dictationStyleID(for: mail) == presetPromptID("Note"))
        #expect(titles(model, for: mail).contains("✓ Note"))
        model.setDictationOverridePromptID("", for: mail.bundleID)

        model.aiUnavailableReason = "Apple Intelligence is off."
        #expect(model.dictationStyleID(for: mail) == DictationModePreset.voiceID)
        #expect(titles(model, for: mail)[1] == "(No clean-up)")
    }

    @Test("a style set from Settings that the menu doesn't list still shows, checked")
    func unlistedStyle() throws {
        let model = makeMenuModel("dictation-menu-unlisted")
        let bullets = try #require(Prompt.builtIns.first { $0.name == "Bullet points" })
        model.settings.dictationCleanupPromptID = bullets.id.uuidString
        let items = titles(model, for: nil)
        #expect(items.contains("✓ Bullet points"))
        #expect(items.filter { $0.hasPrefix("✓ ") }.count == 3)
    }

    @Test("Italian")
    func italian() throws {
        let bundle = try #require(Bundle.main.path(forResource: "it", ofType: "lproj").flatMap(Bundle.init(path:)))
        let model = makeMenuModel("dictation-menu-italian")
        model.settings.dictationCleanupPromptID = presetPromptID("Email")
        let content = model.dictationMenuContent(for: mail, bundle: bundle)
        #expect(content.cleanupLine == "Pulizia: Email, con Apple Intelligence")
        #expect(content.styleHeader == "Stile per Mail")
        #expect(content.styles.prefix(2).map(\.title) == ["Adatto all'app: Email", "Voce"])
        #expect(model.dictationMenuContent(for: nil, bundle: bundle).styleHeader == "Stile predefinito")
    }
}

@MainActor
@Suite("Dictation menu picks")
struct DictationMenuPickTests {
    private let mail = DictationMenuApp(bundleID: "com.apple.mail", name: "Mail")
    private let target = DictationTarget(processID: 7, bundleID: "com.apple.mail", appName: "Mail")

    private func pick(_ title: String, in model: AppModel, for app: DictationMenuApp?) throws {
        let actions = DictationMenuActions(model: model, app: app)
        let menu = DictationMenu.menu(model.dictationMenuContent(for: app), target: actions)
        let index = try #require(menu.items.firstIndex { $0.title == title })
        menu.performActionForItem(at: index)
    }

    @Test("picking a style writes the app's rule; the next take uses it and the take in flight keeps its own")
    func pickForApp() throws {
        let model = makeMenuModel("dictation-pick-app")
        model.settings.dictationCleanupPromptID = presetPromptID("Email")
        let inFlight = model.dictationPipelineConfiguration()

        try pick("Note", in: model, for: mail)

        #expect(model.dictationOverridePromptID(for: mail.bundleID) == presetPromptID("Note"))
        #expect(model.settings.dictationCleanupPromptID == presetPromptID("Email"))
        #expect(stylePrompt(inFlight, for: target)?.id.uuidString == presetPromptID("Email"))
        #expect(stylePrompt(model.dictationPipelineConfiguration(), for: target)?.id.uuidString == presetPromptID("Note"))

        try pick("Voice", in: model, for: mail)
        #expect(stylePrompt(model.dictationPipelineConfiguration(), for: target) == nil)
        #expect(model.dictationOverridePromptID(for: mail.bundleID) == DictationModePreset.voiceID)
    }

    @Test("with no app in front, picking sets the default style")
    func pickDefault() throws {
        let model = makeMenuModel("dictation-pick-default")
        try pick("Message", in: model, for: nil)
        #expect(model.settings.dictationCleanupPromptID == presetPromptID("Message"))
        #expect(model.dictationWorkflows().isEmpty)
        try pick("Voice", in: model, for: nil)
        #expect(model.settings.dictationCleanupPromptID == "")
    }

    @Test("the switches flip their settings; spoken punctuation flips from what the style in front runs")
    func switches() throws {
        let model = makeMenuModel("dictation-pick-switches")
        try pick("Words", in: model, for: mail)
        #expect(!model.settings.dictationCorrectionsEnabled)
        try pick("Use On-Screen Text", in: model, for: mail)
        #expect(model.settings.dictationContextScreen)
        try pick("Spoken Punctuation", in: model, for: mail)
        #expect(model.settings.dictationSpokenPunctuation == true)

        let cleaning = makeMenuModel("dictation-pick-switches-cleanup")
        cleaning.settings.dictationCleanupPromptID = presetPromptID("Email")
        try pick("Spoken Punctuation", in: cleaning, for: mail)
        #expect(cleaning.settings.dictationSpokenPunctuation == false)
    }

    @Test("the menu bar offers the same menu as a Dictation submenu above Recent Dictations")
    func menuBarSubmenu() throws {
        let model = makeMenuModel("dictation-menu-bar")
        var snapshot = MenuBarController.MenuSnapshot(
            mode: .dictationOnly, dictateTitle: "Start Dictation", showsDictation: true, showsMicRecording: true, showsSystemAudio: true
        )
        snapshot.showsDictationMenu = true
        snapshot.showsRecentDictations = true
        let items = MenuBarController.items(for: snapshot, target: nil)
        #expect(Array(items.map(\.title).prefix(3)) == ["Start Dictation", "Dictation", "Recent Dictations"])

        let submenu = try #require(items[1].submenu)
        let delegate = DictationSubmenuDelegate()
        delegate.model = model
        delegate.frontmostApp = { nil }
        delegate.menuNeedsUpdate(submenu)
        let actions = DictationMenuActions(model: model, app: nil)
        let overlay = DictationMenu.menu(model.dictationMenuContent(for: nil), target: actions)
        #expect(submenu.items.map(\.title) == overlay.items.map(\.title))
        #expect(submenu.items.map(\.state) == overlay.items.map(\.state))
    }
}

/// Holds the menu open until `close()`, as menu tracking would, and logs what happened.
@MainActor
private final class HeldMenuPresenter: DictationMenuPresenting {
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

private struct LoggingInserter: TextInserter {
    let log: OSAllocatedUnfairLock<[String]>
    func insert(_ text: String) async throws { log.withLock { $0.append("insert \(text)") } }
}

private final class QuietHotkey: HotkeyMonitor {
    func start(handler: @escaping @Sendable (HotkeyEvent) -> Void) async {}
    func stop() async {}
}

private actor HelloRecorder: DictationRecorder {
    func start() async throws {}
    func stopAndTranscribe() async throws -> String { "hello" }
    func stopAndDiscard() async {}
}

private struct PassThrough: TextPostProcessor {
    func process(_ text: String) async -> String { text }
}

/// Where keyboard focus is: whether Parola is active, its key window, and which app is in front, as the paste's target check reads it.
@MainActor
private struct FocusState: Equatable {
    let parolaActive: Bool
    let keyWindow: ObjectIdentifier?
    let frontmostProcessID: Int32?

    static func now() -> FocusState {
        FocusState(
            parolaActive: NSApp.isActive,
            keyWindow: NSApp.keyWindow.map(ObjectIdentifier.init),
            frontmostProcessID: NSWorkspace.shared.frontmostApplication?.processIdentifier
        )
    }
}

@MainActor
@Suite("Dictation menu on the overlay", .serialized)
struct DictationOverlayMenuTests {
    private func makeController(_ model: AppModel, presenter: HeldMenuPresenter) -> DictationController {
        let controller = DictationController()
        controller.appModel = model
        controller.menuPresenter = presenter
        controller.menuApp = { DictationMenuApp(bundleID: "com.apple.mail", name: "Mail") }
        controller.indicatorStyle = .overlay
        return controller
    }

    private func secondaryClick(_ panel: NSWindow, control: Bool = false) throws {
        let event = try #require(NSEvent.mouseEvent(
            with: control ? .leftMouseDown : .rightMouseDown, location: NSPoint(x: 10, y: 10),
            modifierFlags: control ? .control : [], timestamp: 0, windowNumber: panel.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        panel.sendEvent(event)
    }

    @Test(
        "a secondary click opens the menu in every style and state without taking focus or touching the take",
        arguments: [DictationIndicatorStyle.overlay, .minimal, .notch],
        [DictationCoordinator.State.listening, .transcribing, .failed("The microphone is in use by another app.")]
    )
    func secondaryClickKeepsFocus(style: DictationIndicatorStyle, state: DictationCoordinator.State) throws {
        let model = makeMenuModel("dictation-overlay-menu")
        model.settings.dictationIndicatorStyleRaw = style.rawValue
        let presenter = HeldMenuPresenter()
        let controller = makeController(model, presenter: presenter)
        controller.indicatorStyle = style
        controller.handleStateChange(state, generation: controller.coordinatorGeneration)
        defer { controller.stop() }
        let panel = try #require(controller.hudWindow as? FloatingPanel)
        let before = FocusState.now()

        try secondaryClick(panel)
        #expect(presenter.presented.count == 1)
        #expect(controller.openMenu != nil)
        try secondaryClick(panel, control: true)
        #expect(presenter.presented.count == 1, "a second click while the menu is open opens nothing more")

        let menu = try #require(presenter.presented.first)
        let note = try #require(menu.items.firstIndex { $0.title == "Note" })
        menu.performActionForItem(at: note)
        presenter.close()

        #expect(FocusState.now() == before)
        #expect(!panel.isKeyWindow && !panel.isMainWindow)
        #expect(!panel.canBecomeKey && !panel.canBecomeMain)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(controller.state == state)
        #expect(controller.openMenu == nil)
        #expect(model.dictationOverridePromptID(for: "com.apple.mail") == presetPromptID("Note"))
    }

    @Test("a click on the overlay's style label opens the same menu", arguments: [
        DictationCoordinator.State.listening, .transcribing,
    ])
    func styleLabelOpensTheMenu(state: DictationCoordinator.State) {
        let model = makeMenuModel("dictation-overlay-label")
        model.settings.dictationIndicatorStyleRaw = DictationIndicatorStyle.overlay.rawValue
        let presenter = HeldMenuPresenter()
        let controller = makeController(model, presenter: presenter)
        controller.handleStateChange(state, generation: controller.coordinatorGeneration)
        let hosted = HostedWindow(
            DictationView(model: model, controller: controller, onShowMenu: { controller.showMenu(at: .zero) })
                .frame(width: 400, height: 120)
        )
        defer { hosted.close() }
        let before = FocusState.now()

        #expect(HostedAccessibility.press(endingWith: "HUD.Button.Style", in: hosted.host))
        #expect(presenter.presented.count == 1)
        #expect(presenter.presented.first?.items.first { $0.title == "Dictation Settings…" } != nil)
        #expect(FocusState.now() == before)
        #expect(controller.state == state)
        presenter.close()
    }

    @Test("the minimal dot and the near-field capsule have no style label to click")
    func noLabelWithoutRoom() {
        for style in [DictationIndicatorStyle.minimal, .nearField] {
            let model = makeMenuModel("dictation-overlay-nolabel")
            model.settings.dictationIndicatorStyleRaw = style.rawValue
            let controller = DictationController()
            controller.handleStateChange(.listening, generation: controller.coordinatorGeneration)
            let hosted = HostedWindow(
                DictationView(model: model, controller: controller, onShowMenu: {}).frame(width: 400, height: 120)
            )
            defer { hosted.close() }
            #expect(!HostedAccessibility.press(endingWith: "HUD.Button.Style", in: hosted.host))
        }
    }

    @Test("a take recording when the menu opens goes on, and its text goes in once the menu has closed", .timeLimit(.minutes(1)))
    func takeInFlightInsertsAfterTheMenuCloses() async {
        let model = makeMenuModel("dictation-overlay-take")
        let log = OSAllocatedUnfairLock<[String]>(initialState: [])
        let presenter = HeldMenuPresenter(log: log)
        let controller = makeController(model, presenter: presenter)
        controller.hotkeyFactory = { _, _ in QuietHotkey() }
        controller.recorderFactory = { _ in HelloRecorder() }
        controller.inserterFactory = { LoggingInserter(log: log) }
        controller.start(configuration: DictationController.Configuration(
            pipeline: DictationPipelineConfiguration(modelName: "openai_whisper-tiny", streamingEnabled: false, postProcessor: PassThrough()),
            hotkeyKeyCode: 96,
            mode: .pushToTalk
        ))
        defer { controller.stop() }

        controller.simulatePress()
        await waitUntil { controller.state == .listening }
        controller.showMenu(at: .zero)
        #expect(controller.state == .listening)
        controller.simulateRelease()
        await waitUntil { log.withLock { $0.contains("insert hello") } }

        #expect(log.withLock { $0 } == ["menu open", "menu closed", "insert hello"])
        #expect(controller.openMenu == nil)
    }
}
