import AppKit
import ParolaCore

/// A shortcut that works in every app, besides dictation's own key.
enum SystemShortcut: CaseIterable {
    case recording

    struct Setting {
        var enabled: Bool
        var keyCode: Int
        var modifiers: NSEvent.ModifierFlags
    }

    var sideEffect: BootstrapSideEffect {
        switch self {
        case .recording: .micHotkey
        }
    }

    var feature: ParolaFeature {
        switch self {
        case .recording: .micRecording
        }
    }

    var enabledPath: ReferenceWritableKeyPath<AppModel, Bool> {
        switch self {
        case .recording: \.micHotkeyEnabled
        }
    }

    var keyCodePath: ReferenceWritableKeyPath<AppModel, Int> {
        switch self {
        case .recording: \.micHotkeyKeyCode
        }
    }

    var modifiersPath: ReferenceWritableKeyPath<AppModel, Int> {
        switch self {
        case .recording: \.micHotkeyModifiers
        }
    }

    @MainActor
    func setting(in model: AppModel) -> Setting {
        Setting(
            enabled: model[keyPath: enabledPath],
            keyCode: model[keyPath: keyCodePath],
            modifiers: Self.flags(model[keyPath: modifiersPath])
        )
    }

    static func flags(_ rawValue: Int) -> NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: UInt(rawValue)).intersection(.deviceIndependentFlagsMask)
    }

    @MainActor
    func perform(on model: AppModel) {
        switch self {
        case .recording: model.toggleMicRecording()
        }
    }
}
