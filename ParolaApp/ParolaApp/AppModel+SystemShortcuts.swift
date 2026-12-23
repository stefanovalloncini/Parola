import AppKit
import Carbon.HIToolbox
import Foundation

extension AppModel {
    /// What the other system-wide shortcuts store, for a recorder that must not take their combination; nil is dictation's own recorder.
    func storedShortcuts(besides own: SystemShortcut?) -> [StoredShortcut] {
        var stored: [StoredShortcut] = []
        let editTitle = String(localized: "Edit by voice")
        if own != nil {
            stored.append(StoredShortcut(
                name: String(localized: "Dictation shortcut"), keyCode: settings.dictationKeyCode, modifiers: settings.dictationModifierFlags
            ))
            if let shifted = DictationEditTrigger.shiftedCombination(keyCode: settings.dictationKeyCode, modifiers: settings.dictationModifierFlags) {
                stored.append(StoredShortcut(name: editTitle, keyCode: settings.dictationKeyCode, modifiers: shifted))
            }
        }
        if settings.dictationEditKeyCode != DictationEditTrigger.noKey {
            stored.append(StoredShortcut(name: editTitle, keyCode: settings.dictationEditKeyCode, modifiers: settings.dictationEditModifierFlags))
        }
        if settings.dictationQuestionKeyCode != DictationEditTrigger.noKey {
            stored.append(StoredShortcut(
                name: String(localized: "Ask by voice"), keyCode: settings.dictationQuestionKeyCode, modifiers: settings.dictationQuestionModifierFlags
            ))
        }
        if settings.dictationTranslateKeyCode != DictationEditTrigger.noKey {
            stored.append(StoredShortcut(
                name: String(localized: "Dictate and translate"), keyCode: settings.dictationTranslateKeyCode,
                modifiers: settings.dictationTranslateModifierFlags
            ))
        }
        for shortcut in SystemShortcut.allCases where shortcut != own {
            let setting = shortcut.setting(in: self)
            guard setting.keyCode != SystemShortcut.noKey else { continue }
            stored.append(StoredShortcut(name: shortcut.title, keyCode: setting.keyCode, modifiers: setting.modifiers))
        }
        return stored
    }

    /// The system-wide shortcuts that are switched on and that this build can run, as the Keyboard Shortcuts window lists them.
    func systemWideShortcutEntries(bundle: Bundle = .main) -> [ShortcutCatalog.Entry] {
        var entries: [ShortcutCatalog.Entry] = []
        if settings.dictationEnabled, features.isEnabled(.dictation) {
            entries += Self.dictationShortcutEntries(
                keyCode: settings.dictationKeyCode, modifiers: settings.dictationModifierFlags, mouseButton: settings.dictationMouseButton,
                cancelKeyCode: settings.dictationCancelKeyCode, cancelModifiers: settings.dictationCancelModifierFlags,
                editKeyCode: settings.dictationEditKeyCode, editModifiers: settings.dictationEditModifierFlags,
                questionKeyCode: DictationEditTrigger.questionKey(settings.dictationQuestionKeyCode, features: features),
                questionModifiers: settings.dictationQuestionModifierFlags,
                translateKeyCode: settings.dictationTranslateKeyCode, translateModifiers: settings.dictationTranslateModifierFlags, bundle: bundle
            )
        }
        for shortcut in SystemShortcut.allCases where shortcut.isAvailable(in: features) {
            let setting = shortcut.setting(in: self)
            guard setting.enabled, setting.keyCode != SystemShortcut.noKey else { continue }
            entries.append(ShortcutCatalog.Entry(
                label: shortcut.action(bundle: bundle),
                keys: HotkeyDisplay.description(keyCode: setting.keyCode, modifiers: setting.modifiers)
            ))
        }
        return entries
    }

    /// The dictation key, then the mouse button and the cancel key when the user set them, then the ways to edit and to ask by voice and to translate.
    static func dictationShortcutEntries(
        keyCode: Int, modifiers: NSEvent.ModifierFlags, mouseButton: Int, cancelKeyCode: Int, cancelModifiers: NSEvent.ModifierFlags,
        editKeyCode: Int = DictationEditTrigger.noKey, editModifiers: NSEvent.ModifierFlags = [],
        questionKeyCode: Int = DictationEditTrigger.noKey, questionModifiers: NSEvent.ModifierFlags = [],
        translateKeyCode: Int = DictationEditTrigger.noKey, translateModifiers: NSEvent.ModifierFlags = [], bundle: Bundle = .main
    ) -> [ShortcutCatalog.Entry] {
        let start = String(localized: "Start Dictation", bundle: bundle)
        var entries = [ShortcutCatalog.Entry(label: start, keys: HotkeyDisplay.description(keyCode: keyCode, modifiers: modifiers))]
        if DictationMouseButton.isUsable(mouseButton) {
            entries.append(ShortcutCatalog.Entry(label: start, keys: DictationMouseButton.displayName(mouseButton, bundle: bundle)))
        }
        if cancelKeyCode != Int(kVK_Escape) || !cancelModifiers.isEmpty {
            entries.append(ShortcutCatalog.Entry(
                label: String(localized: "Cancel Dictation", bundle: bundle),
                keys: HotkeyDisplay.description(keyCode: cancelKeyCode, modifiers: cancelModifiers)
            ))
        }
        let edit = String(localized: "Edit by Voice", bundle: bundle)
        if DictationEditTrigger.shiftEdits(dictationModifiers: modifiers) {
            entries.append(ShortcutCatalog.Entry(label: edit, keys: HotkeyDisplay.description(keyCode: keyCode, modifiers: modifiers.union(.shift))))
        }
        if editKeyCode != DictationEditTrigger.noKey {
            entries.append(ShortcutCatalog.Entry(label: edit, keys: HotkeyDisplay.description(keyCode: editKeyCode, modifiers: editModifiers)))
        }
        if questionKeyCode != DictationEditTrigger.noKey {
            entries.append(ShortcutCatalog.Entry(
                label: String(localized: "Ask by Voice", bundle: bundle),
                keys: HotkeyDisplay.description(keyCode: questionKeyCode, modifiers: questionModifiers)
            ))
        }
        if translateKeyCode != DictationEditTrigger.noKey {
            entries.append(ShortcutCatalog.Entry(
                label: String(localized: "Dictate and Translate", bundle: bundle),
                keys: HotkeyDisplay.description(keyCode: translateKeyCode, modifiers: translateModifiers)
            ))
        }
        return entries
    }
}
