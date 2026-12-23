import AppKit
import ParolaCore
import ParolaDictation

/// The app a dictation goes into, as the dictation menu names it, with the page it shows when that was read.
struct DictationMenuApp: Equatable {
    let bundleID: String
    let name: String
    var url: URL?

    init(bundleID: String, name: String, url: URL? = nil) {
        self.bundleID = bundleID
        self.name = name
        self.url = url
    }

    /// The app in front, or nil while Parola is: a status item menu or a non-activating panel leaves it in front.
    @MainActor
    static func frontmost() -> DictationMenuApp? {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
              id != Bundle.main.bundleIdentifier else { return nil }
        return DictationMenuApp(bundleID: id, name: app.localizedName ?? id)
    }
}

/// Which rule decides the style for a target: a site's rule, the app's row, or the default style.
enum DictationStyleScope: Equatable {
    case site(rule: Int, name: String)
    case app
    case defaultStyle
}

/// What the dictation menu shows, for the overlay and the menu bar alike.
struct DictationMenuContent: Equatable {
    struct Style: Equatable {
        /// A prompt id, or the Voice style's id for no clean-up.
        let id: String
        let title: String
        let checked: Bool
    }

    var modelLine: String
    var cleanupLine: String
    var styleHeader: String
    /// Said when the app has site rules but the page in front isn't known, so the style shown may not be the one that runs.
    var siteNote: String?
    var styles: [Style]
    var prompts: [Style]
    var corrections: Bool
    var spokenPunctuation: Bool
    var spokenPunctuationAvailable: Bool
    var screenText: Bool
    /// The saved prompts Apply Prompt to Selection offers.
    var selectionPrompts: [Style] = []
}

extension AppModel {
    func isDictationStyle(_ id: String) -> Bool {
        id == DictationModePreset.voiceID || id == DictationModePreset.fitsAppID || dictationPrompt(id: id) != nil
    }

    /// Whether anything can run a clean-up now; without it Fits the app is Voice.
    var dictationCanCleanUp: Bool { aiEnabled && isAIAvailable(for: .dictationCleanup) }

    /// Whether the page this browser shows can change the style a take into it runs.
    func dictationReadsPage(of bundleID: String) -> Bool {
        !urlDictationRules(for: bundleID).isEmpty || dictationStyleDependsOnPage(for: DictationMenuApp(bundleID: bundleID, name: ""))
    }

    /// True while Fits the app decides for a browser and the page it shows isn't known.
    private func dictationStyleDependsOnPage(for app: DictationMenuApp?) -> Bool {
        guard let app, app.url == nil, BrowserURLResolver.supportedBundleIDs.contains(app.bundleID) else { return false }
        return dictationStyleChoice(for: app) == DictationModePreset.fitsAppID && dictationCanCleanUp
    }

    /// The rule a take into `app` takes its style from, as `DictationWorkflowMap.resolve` picks it.
    func dictationStyleScope(for app: DictationMenuApp?) -> DictationStyleScope {
        guard let app else { return .defaultStyle }
        if let url = app.url {
            let rules = urlDictationRules(for: app.bundleID)
            if let index = rules.firstIndex(where: { $0.matches(url: url) }),
               let id = rules[index].promptID, isDictationStyle(id) {
                return .site(rule: index, name: url.host ?? rules[index].urlPattern ?? "")
            }
        }
        return .app
    }

    /// The style a dictation into `app` runs, once Fits the app has picked one.
    func dictationStyleID(for app: DictationMenuApp?) -> String {
        let choice = dictationStyleChoice(for: app)
        guard choice == DictationModePreset.fitsAppID else { return choice }
        return dictationCanCleanUp ? DictationModePreset.styleID(choice, bundleID: app?.bundleID, url: app?.url) : DictationModePreset.voiceID
    }

    /// The style set for `app`: the site's rule, else the app's, else the default style.
    func dictationStyleChoice(for app: DictationMenuApp?) -> String {
        switch dictationStyleScope(for: app) {
        case .site(let rule, _):
            if let app, let id = urlDictationRules(for: app.bundleID)[rule].promptID { return id }
        case .app:
            if let app {
                let own = dictationOverridePromptID(for: app.bundleID)
                if !own.isEmpty { return own }
            }
        case .defaultStyle:
            break
        }
        return isDictationStyle(settings.dictationCleanupPromptID) ? settings.dictationCleanupPromptID : DictationModePreset.voiceID
    }

    func dictationStyleName(id: String, bundle: Bundle = .main) -> String {
        if id == DictationModePreset.fitsAppID { return String(localized: "Fits the app", bundle: bundle) }
        if let preset = DictationModePreset.builtIns.first(where: { ($0.promptID?.uuidString ?? DictationModePreset.voiceID) == id }) {
            return bundle.localizedString(forKey: preset.name, value: preset.name, table: nil)
        }
        return dictationPrompt(id: id)?.displayName(bundle: bundle) ?? id
    }

    /// The language the text step will use for `app`: a site's or app's rule, else the dictation language. Nil on auto-detect.
    func dictationTextLanguage(for app: DictationMenuApp?) -> String? {
        let resolved = DictationWorkflowMap.resolve(in: dictationWorkflows(), bundleID: app?.bundleID, url: app?.url)
        return resolved.language ?? settings.selectedLanguage
    }

    /// Spoken punctuation as it runs for `app`'s style: the switch once flipped, else on only with a clean-up.
    func dictationSpokenPunctuationIsOn(for app: DictationMenuApp?) -> Bool {
        spokenPunctuationIsOn(withCleanup: dictationStyleID(for: app) != DictationModePreset.voiceID)
    }

    func dictationMenuContent(for app: DictationMenuApp?, bundle: Bundle = .main) -> DictationMenuContent {
        let scope = dictationStyleScope(for: app)
        let styleID = dictationStyleID(for: app)
        let residency = modelResidency
        let model = ModelCatalog.dictationModel(
            picked: dictationPickedModel, language: settings.selectedLanguage, isInstalled: { residency.isInstalled($0) }
        ).model
        let cleanupLine: String
        if styleID == DictationModePreset.voiceID {
            cleanupLine = String(localized: "No clean-up", bundle: bundle)
        } else {
            let choice = resolvedLanguageModelChoice(for: .dictationCleanup)
            let service = choice == .onDevice ? String(localized: "Apple Intelligence", bundle: bundle) : languageModelServiceName(for: choice) ?? ""
            cleanupLine = String(localized: "Clean-up: \(dictationStyleName(id: styleID, bundle: bundle)), with \(service)", bundle: bundle)
        }
        let choice = dictationStyleChoice(for: app)
        let fits = DictationMenuContent.Style(
            id: DictationModePreset.fitsAppID, title: fitsAppTitle(for: app, bundle: bundle), checked: choice == DictationModePreset.fitsAppID
        )
        let styles = [fits] + DictationModePreset.builtIns.map { preset in
            let id = preset.promptID?.uuidString ?? DictationModePreset.voiceID
            return DictationMenuContent.Style(id: id, title: dictationStyleName(id: id, bundle: bundle), checked: id == choice)
        }
        var prompts = cachedDictationUserPrompts.map {
            DictationMenuContent.Style(id: $0.id.uuidString, title: $0.name, checked: $0.id.uuidString == choice)
        }
        if !(styles + prompts).contains(where: \.checked) {
            prompts.append(DictationMenuContent.Style(id: choice, title: dictationStyleName(id: choice, bundle: bundle), checked: true))
        }
        let header: String
        var siteNote: String?
        switch scope {
        case .site(_, let name):
            header = String(localized: "Style on \(name)", bundle: bundle)
        case .app:
            let name = app?.name ?? ""
            header = String(localized: "Style in \(name)", bundle: bundle)
            if let app, app.url == nil, !urlDictationRules(for: app.bundleID).isEmpty {
                siteNote = String(localized: "Sites with their own rule keep it", bundle: bundle)
            } else if dictationStyleDependsOnPage(for: app) {
                siteNote = String(localized: "The page in front decides", bundle: bundle)
            }
        case .defaultStyle:
            header = String(localized: "Default Style", bundle: bundle)
        }
        let canPunctuate = VoiceCommands.supports(language: dictationTextLanguage(for: app))
        return DictationMenuContent(
            modelLine: String(localized: "Model: \(Self.modelLabel(model)), on this Mac", bundle: bundle),
            cleanupLine: cleanupLine,
            styleHeader: header,
            siteNote: siteNote,
            styles: styles,
            prompts: prompts,
            corrections: settings.dictationCorrectionsEnabled,
            spokenPunctuation: canPunctuate && dictationSpokenPunctuationIsOn(for: app),
            spokenPunctuationAvailable: canPunctuate,
            screenText: settings.dictationContextScreen,
            selectionPrompts: (Prompt.selectionBuiltIns + cachedDictationUserPrompts).map {
                DictationMenuContent.Style(id: $0.id.uuidString, title: $0.displayName(bundle: bundle), checked: false)
            }
        )
    }

    /// Names the style it comes to in `app`, unless that depends on a page nobody read.
    private func fitsAppTitle(for app: DictationMenuApp?, bundle: Bundle) -> String {
        let name = dictationStyleName(id: DictationModePreset.fitsAppID, bundle: bundle)
        guard let app, dictationCanCleanUp, app.url != nil || !BrowserURLResolver.supportedBundleIDs.contains(app.bundleID) else { return name }
        let style = DictationModePreset.styleID(DictationModePreset.fitsAppID, bundleID: app.bundleID, url: app.url)
        return String(localized: "\(name): \(dictationStyleName(id: style, bundle: bundle))", bundle: bundle)
    }

    /// Writes the rule the style came from: the site's, the app's row (as Settings ▸ Dictation edits it), or the default. A take already recording keeps the style it started with.
    func setDictationStyle(_ id: String, for app: DictationMenuApp?) {
        switch dictationStyleScope(for: app) {
        case .site(let rule, _):
            if let app { updateDictationURLRule(for: app.bundleID, at: rule) { $0.promptID = id } }
        case .app:
            if let app { setDictationOverridePromptID(id, for: app.bundleID) }
        case .defaultStyle:
            settings.dictationCleanupPromptID = id == DictationModePreset.voiceID ? "" : id
        }
    }

    func toggleDictationSpokenPunctuation(for app: DictationMenuApp?) {
        settings.dictationSpokenPunctuation = !dictationSpokenPunctuationIsOn(for: app)
    }
}

/// The one builder for the dictation menu, so the overlay's menu and the menu bar's submenu can't drift.
@MainActor
enum DictationMenu {
    static func menu(_ content: DictationMenuContent, target: DictationMenuActions) -> NSMenu {
        let menu = NSMenu()
        populate(menu, with: content, target: target)
        return menu
    }

    static func populate(_ menu: NSMenu, with content: DictationMenuContent, target: DictationMenuActions) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        menu.addItem(line(content.modelLine, id: "DictationMenu.Model"))
        menu.addItem(line(content.cleanupLine, id: "DictationMenu.Cleanup"))
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: content.styleHeader))
        if let note = content.siteNote { menu.addItem(line(note, id: "DictationMenu.SiteNote")) }
        for style in content.styles { menu.addItem(styleItem(style, target: target)) }
        if !content.prompts.isEmpty {
            menu.addItem(.separator())
            for prompt in content.prompts { menu.addItem(styleItem(prompt, target: target)) }
        }
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Words"), #selector(DictationMenuActions.toggleCorrections(_:)), target, id: "DictationMenu.Words", on: content.corrections))
        let punctuation = item(String(localized: "Spoken Punctuation"), #selector(DictationMenuActions.toggleSpokenPunctuation(_:)), target, id: "DictationMenu.SpokenPunctuation", on: content.spokenPunctuation)
        punctuation.isEnabled = content.spokenPunctuationAvailable
        menu.addItem(punctuation)
        menu.addItem(item(String(localized: "Use On-Screen Text"), #selector(DictationMenuActions.toggleScreenText(_:)), target, id: "DictationMenu.ScreenText", on: content.screenText))
        menu.addItem(.separator())
        menu.addItem(selectionPromptsItem(content.selectionPrompts, target: target))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Dictation Settings…"), #selector(DictationMenuActions.openSettings(_:)), target, id: "DictationMenu.Settings"))
    }

    private static func selectionPromptsItem(_ prompts: [DictationMenuContent.Style], target: DictationMenuActions) -> NSMenuItem {
        let parent = NSMenuItem(title: String(localized: "Apply Prompt to Selection"), action: nil, keyEquivalent: "")
        parent.identifier = NSUserInterfaceItemIdentifier("DictationMenu.ApplyPrompt")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for prompt in prompts {
            let entry = item(prompt.title, #selector(DictationMenuActions.applyPrompt(_:)), target, id: "DictationMenu.ApplyPrompt.Item")
            entry.representedObject = prompt.id
            submenu.addItem(entry)
        }
        parent.submenu = submenu
        parent.isEnabled = !prompts.isEmpty
        return parent
    }

    private static func line(_ title: String, id: String) -> NSMenuItem {
        let line = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        line.isEnabled = false
        line.identifier = NSUserInterfaceItemIdentifier(id)
        return line
    }

    private static func styleItem(_ style: DictationMenuContent.Style, target: DictationMenuActions) -> NSMenuItem {
        let styleItem = item(style.title, #selector(DictationMenuActions.pickStyle(_:)), target, id: "DictationMenu.Style", on: style.checked)
        styleItem.representedObject = style.id
        return styleItem
    }

    private static func item(_ title: String, _ action: Selector, _ target: DictationMenuActions, id: String, on: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = target
        item.identifier = NSUserInterfaceItemIdentifier(id)
        item.state = on ? .on : .off
        return item
    }
}

/// The dictation menu's actions. None of them brings Parola forward except Dictation Settings…, so the app being dictated into keeps its focus.
@MainActor
final class DictationMenuActions: NSObject {
    private weak var model: AppModel?
    let app: DictationMenuApp?

    init(model: AppModel, app: DictationMenuApp?) {
        self.model = model
        self.app = app
    }

    @objc func pickStyle(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        model?.setDictationStyle(id, for: app)
    }

    @objc func toggleCorrections(_ sender: NSMenuItem) {
        model?.settings.dictationCorrectionsEnabled.toggle()
    }

    @objc func toggleSpokenPunctuation(_ sender: NSMenuItem) {
        model?.toggleDictationSpokenPunctuation(for: app)
    }

    @objc func toggleScreenText(_ sender: NSMenuItem) {
        model?.settings.dictationContextScreen.toggle()
    }

    @objc func applyPrompt(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        model?.applyPromptToSelection(id: id)
    }

    @objc func openSettings(_ sender: NSMenuItem) {
        NSApp.activate(ignoringOtherApps: true)
        model?.openSettings(route: .dictation)
    }
}

/// A menu outside the overlay that the controller closes before text goes in.
@MainActor
protocol DictationOpenMenuClosing: AnyObject {
    var hasOpenMenu: Bool { get }
    func cancelOpenMenu()
}

/// Shows the overlay's menu. `present` calls `closed` once the menu is gone; `dismiss` closes it early.
@MainActor
protocol DictationMenuPresenting: AnyObject {
    func present(_ menu: NSMenu, at screenPoint: NSPoint, closed: @escaping @MainActor () -> Void)
    func dismiss(_ menu: NSMenu)
}

/// A menu popped up with no view tracks on its own without activating Parola, like a status item's menu.
@MainActor
final class PopUpDictationMenuPresenter: DictationMenuPresenting {
    func present(_ menu: NSMenu, at screenPoint: NSPoint, closed: @escaping @MainActor () -> Void) {
        menu.popUp(positioning: nil, at: screenPoint, in: nil)
        closed()
    }

    func dismiss(_ menu: NSMenu) {
        menu.cancelTrackingWithoutAnimation()
    }
}
