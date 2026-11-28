import AppKit
import Foundation

extension AppModel {
    /// What the other system-wide shortcuts store, for a recorder that must not take their combination; nil is dictation's own recorder.
    func storedShortcuts(besides own: SystemShortcut?) -> [StoredShortcut] {
        var stored: [StoredShortcut] = []
        if own != nil {
            stored.append(StoredShortcut(
                name: String(localized: "Dictation shortcut"), keyCode: dictationKeyCode, modifiers: dictationModifierFlags
            ))
        }
        for shortcut in SystemShortcut.allCases where shortcut != own {
            let setting = shortcut.setting(in: self)
            stored.append(StoredShortcut(name: shortcut.title, keyCode: setting.keyCode, modifiers: setting.modifiers))
        }
        return stored
    }

    /// The system-wide shortcuts that are switched on and that this build can run, as the Keyboard Shortcuts window lists them.
    func systemWideShortcutEntries(bundle: Bundle = .main) -> [ShortcutCatalog.Entry] {
        var entries: [ShortcutCatalog.Entry] = []
        if dictationEnabled, features.isEnabled(.dictation) {
            entries.append(ShortcutCatalog.Entry(
                label: String(localized: "Start Dictation", bundle: bundle),
                keys: HotkeyDisplay.description(keyCode: dictationKeyCode, modifiers: dictationModifierFlags)
            ))
        }
        for shortcut in SystemShortcut.allCases where features.isEnabled(shortcut.feature) {
            let setting = shortcut.setting(in: self)
            guard setting.enabled else { continue }
            entries.append(ShortcutCatalog.Entry(
                label: shortcut.action(bundle: bundle),
                keys: HotkeyDisplay.description(keyCode: setting.keyCode, modifiers: setting.modifiers)
            ))
        }
        return entries
    }
}
