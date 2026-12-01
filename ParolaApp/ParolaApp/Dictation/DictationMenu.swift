import AppKit
import ParolaCore
import ParolaDictation

/// The app a dictation goes into, as the dictation menu names it.
struct DictationMenuApp: Equatable {
    let bundleID: String
    let name: String

    /// The app in front, or nil while Parola is: a status item menu or a non-activating panel leaves it in front.
    @MainActor
    static func frontmost() -> DictationMenuApp? {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
              id != Bundle.main.bundleIdentifier else { return nil }
        return DictationMenuApp(bundleID: id, name: app.localizedName ?? id)
    }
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
    var styles: [Style]
    var prompts: [Style]
    var corrections: Bool
    var spokenPunctuation: Bool
    var screenText: Bool
}

extension AppModel {
    /// The style a dictation into `app` runs: that app's own rule, else the default style.
    func dictationStyleID(for app: DictationMenuApp?) -> String {
        if let app {
            let own = dictationOverridePromptID(for: app.bundleID)
            if !own.isEmpty { return own }
        }
        guard dictationPrompt(id: dictationCleanupPromptID) != nil else { return DictationModePreset.voiceID }
        return dictationCleanupPromptID
    }

    func dictationStyleName(id: String, bundle: Bundle = .main) -> String {
        if let preset = DictationModePreset.builtIns.first(where: { ($0.promptID?.uuidString ?? DictationModePreset.voiceID) == id }) {
            return bundle.localizedString(forKey: preset.name, value: preset.name, table: nil)
        }
        return dictationPrompt(id: id)?.displayName(bundle: bundle) ?? id
    }

    /// Spoken punctuation as it runs for `app`'s style: the switch once flipped, else on only with a clean-up.
    func dictationSpokenPunctuationIsOn(for app: DictationMenuApp?) -> Bool {
        spokenPunctuationIsOn(withCleanup: dictationStyleID(for: app) != DictationModePreset.voiceID)
    }

    func dictationMenuContent(for app: DictationMenuApp?, bundle: Bundle = .main) -> DictationMenuContent {
        let styleID = dictationStyleID(for: app)
        let residency = modelResidency
        let model = ModelCatalog.dictationModel(
            picked: dictationPickedModel, language: selectedLanguage, isInstalled: { residency.isInstalled($0) }
        ).model
        let cleanupLine: String
        if styleID == DictationModePreset.voiceID {
            cleanupLine = String(localized: "No clean-up", bundle: bundle)
        } else {
            let choice = resolvedLanguageModelChoice(for: .dictationCleanup)
            let service = choice == .onDevice ? String(localized: "Apple Intelligence", bundle: bundle) : aiService(for: choice)?.name ?? ""
            cleanupLine = String(localized: "Clean-up: \(dictationStyleName(id: styleID, bundle: bundle)), with \(service)", bundle: bundle)
        }
        let styles = DictationModePreset.builtIns.map { preset in
            let id = preset.promptID?.uuidString ?? DictationModePreset.voiceID
            return DictationMenuContent.Style(id: id, title: dictationStyleName(id: id, bundle: bundle), checked: id == styleID)
        }
        var prompts = cachedDictationUserPrompts.map {
            DictationMenuContent.Style(id: $0.id.uuidString, title: $0.name, checked: $0.id.uuidString == styleID)
        }
        if !(styles + prompts).contains(where: \.checked) {
            prompts.append(DictationMenuContent.Style(id: styleID, title: dictationStyleName(id: styleID, bundle: bundle), checked: true))
        }
        return DictationMenuContent(
            modelLine: String(localized: "Model: \(Self.modelLabel(model)), on this Mac", bundle: bundle),
            cleanupLine: cleanupLine,
            styleHeader: app.map { String(localized: "Style in \($0.name)", bundle: bundle) } ?? String(localized: "Default Style", bundle: bundle),
            styles: styles,
            prompts: prompts,
            corrections: dictationCorrectionsEnabled,
            spokenPunctuation: dictationSpokenPunctuationIsOn(for: app),
            screenText: dictationContextScreen
        )
    }

    /// The same per-app rule Settings ▸ Dictation edits; with no app, the default style. A take already recording keeps the style it started with.
    func setDictationStyle(_ id: String, for app: DictationMenuApp?) {
        if let app {
            setDictationOverridePromptID(id, for: app.bundleID)
        } else {
            dictationCleanupPromptID = id == DictationModePreset.voiceID ? "" : id
        }
    }

    func toggleDictationSpokenPunctuation(for app: DictationMenuApp?) {
        dictationSpokenPunctuation = !dictationSpokenPunctuationIsOn(for: app)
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
        for style in content.styles { menu.addItem(styleItem(style, target: target)) }
        if !content.prompts.isEmpty {
            menu.addItem(.separator())
            for prompt in content.prompts { menu.addItem(styleItem(prompt, target: target)) }
        }
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Corrections"), #selector(DictationMenuActions.toggleCorrections(_:)), target, id: "DictationMenu.Corrections", on: content.corrections))
        menu.addItem(item(String(localized: "Spoken Punctuation"), #selector(DictationMenuActions.toggleSpokenPunctuation(_:)), target, id: "DictationMenu.SpokenPunctuation", on: content.spokenPunctuation))
        menu.addItem(item(String(localized: "Use On-Screen Text"), #selector(DictationMenuActions.toggleScreenText(_:)), target, id: "DictationMenu.ScreenText", on: content.screenText))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Dictation Settings…"), #selector(DictationMenuActions.openSettings(_:)), target, id: "DictationMenu.Settings"))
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
        model?.dictationCorrectionsEnabled.toggle()
    }

    @objc func toggleSpokenPunctuation(_ sender: NSMenuItem) {
        model?.toggleDictationSpokenPunctuation(for: app)
    }

    @objc func toggleScreenText(_ sender: NSMenuItem) {
        model?.dictationContextScreen.toggle()
    }

    @objc func openSettings(_ sender: NSMenuItem) {
        NSApp.activate(ignoringOtherApps: true)
        model?.openSettings(route: .dictation)
    }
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
