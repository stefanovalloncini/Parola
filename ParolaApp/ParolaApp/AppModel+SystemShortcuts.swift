import AppKit
import Carbon.HIToolbox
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
            entries += Self.dictationShortcutEntries(
                keyCode: dictationKeyCode, modifiers: dictationModifierFlags, mouseButton: dictationMouseButton,
                cancelKeyCode: dictationCancelKeyCode, cancelModifiers: dictationCancelModifierFlags, bundle: bundle
            )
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

    /// The dictation key, then the mouse button and the cancel key when the user set them.
    nonisolated static func dictationShortcutEntries(
        keyCode: Int, modifiers: NSEvent.ModifierFlags, mouseButton: Int, cancelKeyCode: Int, cancelModifiers: NSEvent.ModifierFlags,
        bundle: Bundle = .main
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
        return entries
    }
}
