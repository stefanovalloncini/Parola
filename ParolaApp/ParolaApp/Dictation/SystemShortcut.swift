import AppKit
import ParolaCore

/// A shortcut that works in every app, besides dictation's own key.
enum SystemShortcut: CaseIterable {
    case recording
    case liveCaptions
    case scratchpad

    struct Setting {
        var enabled: Bool
        var keyCode: Int
        var modifiers: NSEvent.ModifierFlags
    }

    var sideEffect: BootstrapSideEffect {
        switch self {
        case .recording: .micHotkey
        case .liveCaptions: .captionsHotkey
        case .scratchpad: .scratchpadHotkey
        }
    }

    var feature: ParolaFeature {
        switch self {
        case .recording: .micRecording
        case .liveCaptions: .liveCaptions
        case .scratchpad: .dictation
        }
    }

    @MainActor var enabledPath: ReferenceWritableKeyPath<AppModel, Bool> {
        switch self {
        case .recording: \.micHotkeyEnabled
        case .liveCaptions: \.captionsHotkeyEnabled
        case .scratchpad: \.scratchpadHotkeyEnabled
        }
    }

    @MainActor var keyCodePath: ReferenceWritableKeyPath<AppModel, Int> {
        switch self {
        case .recording: \.micHotkeyKeyCode
        case .liveCaptions: \.captionsHotkeyKeyCode
        case .scratchpad: \.scratchpadHotkeyKeyCode
        }
    }

    @MainActor var modifiersPath: ReferenceWritableKeyPath<AppModel, Int> {
        switch self {
        case .recording: \.micHotkeyModifiers
        case .liveCaptions: \.captionsHotkeyModifiers
        case .scratchpad: \.scratchpadHotkeyModifiers
        }
    }

    /// The name of its Settings row, which another recorder's refusal gives.
    var title: String {
        switch self {
        case .recording: String(localized: "Recording shortcut")
        case .liveCaptions: String(localized: "Live Captions shortcut")
        case .scratchpad: String(localized: "Scratchpad shortcut")
        }
    }

    /// What a press does, named as the menus name it.
    func action(bundle: Bundle = .main) -> String {
        switch self {
        case .recording: String(localized: "Start or Stop Recording", bundle: bundle)
        case .liveCaptions: String(localized: "Toggle Live Captions", bundle: bundle)
        case .scratchpad: String(localized: "Show or Hide Scratchpad", bundle: bundle)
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
        case .recording:
            model.toggleMicRecording()
        case .liveCaptions:
            // The window that says why captions can't start may be behind the app in front.
            if model.liveCaptions?.isActive != true, model.liveCaptionsUnavailableReason != nil { model.refusalBeep?() }
            model.toggleLiveCaptions()
        case .scratchpad:
            model.scratchpad?.toggle()
        }
    }
}
