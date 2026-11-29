import AppKit
import Testing
@testable import Parola

@MainActor
@Suite("Settings window opener")
struct SettingsWindowOpenerTests {
    @Test("opens Settings through the app menu's ⌘, item")
    func performsTheSettingsItem() {
        let target = MenuTarget()
        let menu = appMenu(target: target, settingsKey: ",", settingsModifiers: .command)

        SettingsWindowOpener.open(appMenu: menu)

        #expect(target.picked == ["Settings…"])
    }

    @Test("sends the item's action straight to its target, so the menu bar title never flashes")
    func skipsTheMenuHighlight() {
        let target = MenuTarget()
        let menu = appMenu(target: target, settingsKey: ",", settingsModifiers: .command)
        let menuSends = SendCount()
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.willSendActionNotification, object: menu, queue: nil) { _ in
            MainActor.assumeIsolated { menuSends.count += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        SettingsWindowOpener.open(appMenu: menu)

        #expect(target.picked == ["Settings…"])
        #expect(menuSends.count == 0)
    }

    @Test("a ⌘, item its menu disables or its target refuses opens nothing, as the key would")
    func respectsTheItemsEnabledState() {
        let target = MenuTarget()
        let menu = appMenu(target: target, settingsKey: ",", settingsModifiers: .command)
        menu.autoenablesItems = false
        menu.items.first { $0.keyEquivalent == "," }?.isEnabled = false
        SettingsWindowOpener.open(appMenu: menu)
        #expect(target.picked.isEmpty)

        let refuser = MenuTarget(refuses: true)
        SettingsWindowOpener.open(appMenu: appMenu(target: refuser, settingsKey: ",", settingsModifiers: .command))
        #expect(refuser.picked.isEmpty)
    }

    @Test("while an app-modal alert runs, the item opens nothing; once it ends, it opens Settings")
    func waitsOutAModalSession() {
        let target = MenuTarget()
        let menu = appMenu(target: target, settingsKey: ",", settingsModifiers: .command)
        let alert = ModalWindow()
        alert.orderFront(nil)
        let session = NSApp.beginModalSession(for: alert)
        SettingsWindowOpener.open(appMenu: menu)
        NSApp.endModalSession(session)
        alert.orderOut(nil)
        #expect(target.picked.isEmpty)

        SettingsWindowOpener.open(appMenu: menu)
        #expect(target.picked == ["Settings…"])
    }

    @Test("a menu with no ⌘, item opens nothing")
    func needsTheCommandComma() {
        let target = MenuTarget()
        let menu = appMenu(target: target, settingsKey: ",", settingsModifiers: [.command, .option])

        SettingsWindowOpener.open(appMenu: menu)

        #expect(target.picked.isEmpty)
    }

    private func appMenu(target: MenuTarget, settingsKey: String, settingsModifiers: NSEvent.ModifierFlags) -> NSMenu {
        let menu = NSMenu()
        for (title, key) in [("About Parola", ""), ("Settings…", settingsKey), ("Hide Parola", "h")] {
            let item = NSMenuItem(title: title, action: #selector(MenuTarget.pick(_:)), keyEquivalent: key)
            item.target = target
            if title == "Settings…" { item.keyEquivalentModifierMask = settingsModifiers }
            menu.addItem(item)
            if title == "About Parola" { menu.addItem(.separator()) }
        }
        return menu
    }

    @MainActor
    private final class SendCount {
        var count = 0
    }

    private final class MenuTarget: NSObject, NSMenuItemValidation {
        var picked: [String] = []
        let refuses: Bool

        init(refuses: Bool = false) {
            self.refuses = refuses
        }

        @objc func pick(_ sender: NSMenuItem) {
            picked.append(sender.title)
        }

        func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { !refuses }
    }

    /// AppKit pulls a titled window onto a screen and centres the one a modal session shows; this one stays off every screen.
    private final class ModalWindow: NSWindow {
        convenience init() {
            self.init(contentRect: NSRect(origin: OffscreenWindow.origin, size: NSSize(width: 200, height: 100)), styleMask: [.titled], backing: .buffered, defer: false)
            isReleasedWhenClosed = false
            setFrameOrigin(OffscreenWindow.origin)
        }

        override func center() {}

        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }
}
