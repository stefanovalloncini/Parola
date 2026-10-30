import SwiftUI

struct CommandShortcut: Equatable {
    let key: String
    let modifiers: EventModifiers

    init(_ key: String, _ modifiers: EventModifiers = .command) {
        self.key = key
        self.modifiers = modifiers
    }

    var glyphs: [String] {
        var glyphs: [String] = []
        if modifiers.contains(.control) { glyphs.append("⌃") }
        if modifiers.contains(.option) { glyphs.append("⌥") }
        if modifiers.contains(.shift) { glyphs.append("⇧") }
        if modifiers.contains(.command) { glyphs.append("⌘") }
        glyphs.append(key.uppercased())
        return glyphs
    }
}

/// One thing the palette can run: the menus' own title, key and enabled state, so a command reads the same in both places.
struct AppCommand: Identifiable {
    let id: String
    let title: String
    let symbol: String
    var shortcut: CommandShortcut?
    var isEnabled = true
    var isSetting = false
    let run: @MainActor () -> Void
}
