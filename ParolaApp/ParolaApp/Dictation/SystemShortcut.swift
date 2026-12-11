import AppKit
import ParolaCore

/// A shortcut that works in every app, besides dictation's own key.
enum SystemShortcut: CaseIterable {
    case recording
    case liveCaptions
    case scratchpad
    case pauseRecording
    case addMarker
    case muteMicrophone

    struct Setting {
        var enabled: Bool
        var keyCode: Int
        var modifiers: NSEvent.ModifierFlags
    }

    /// The key code of a shortcut nobody recorded a key for yet.
    static let noKey = -1

    var sideEffect: BootstrapSideEffect {
        switch self {
        case .recording: .micHotkey
        case .liveCaptions: .captionsHotkey
        case .scratchpad: .scratchpadHotkey
        case .pauseRecording, .addMarker, .muteMicrophone: .takeHotkeys
        }
    }

    /// Acts on the running take, so it holds its key only while one records or pauses, and lets other apps have it otherwise.
    var needsTake: Bool {
        switch self {
        case .recording, .liveCaptions, .scratchpad: false
        case .pauseRecording, .addMarker, .muteMicrophone: true
        }
    }

    func isAvailable(in features: FeatureSet) -> Bool {
        switch self {
        case .recording: features.isEnabled(.micRecording)
        case .liveCaptions: features.isEnabled(.liveCaptions)
        case .scratchpad: features.isEnabled(.dictation)
        case .pauseRecording, .addMarker, .muteMicrophone: features.isEnabled(.micRecording) || features.isEnabled(.meetings)
        }
    }

    @MainActor var enabledPath: ReferenceWritableKeyPath<UserSettings, Bool> {
        switch self {
        case .recording: \.micHotkeyEnabled
        case .liveCaptions: \.captionsHotkeyEnabled
        case .scratchpad: \.scratchpadHotkeyEnabled
        case .pauseRecording: \.pauseHotkeyEnabled
        case .addMarker: \.markerHotkeyEnabled
        case .muteMicrophone: \.muteHotkeyEnabled
        }
    }

    @MainActor var keyCodePath: ReferenceWritableKeyPath<UserSettings, Int> {
        switch self {
        case .recording: \.micHotkeyKeyCode
        case .liveCaptions: \.captionsHotkeyKeyCode
        case .scratchpad: \.scratchpadHotkeyKeyCode
        case .pauseRecording: \.pauseHotkeyKeyCode
        case .addMarker: \.markerHotkeyKeyCode
        case .muteMicrophone: \.muteHotkeyKeyCode
        }
    }

    @MainActor var modifiersPath: ReferenceWritableKeyPath<UserSettings, Int> {
        switch self {
        case .recording: \.micHotkeyModifiers
        case .liveCaptions: \.captionsHotkeyModifiers
        case .scratchpad: \.scratchpadHotkeyModifiers
        case .pauseRecording: \.pauseHotkeyModifiers
        case .addMarker: \.markerHotkeyModifiers
        case .muteMicrophone: \.muteHotkeyModifiers
        }
    }

    /// The name of its Settings row, which another recorder's refusal gives.
    var title: String {
        switch self {
        case .recording: String(localized: "Recording shortcut")
        case .liveCaptions: String(localized: "Live Captions shortcut")
        case .scratchpad: String(localized: "Scratchpad shortcut")
        case .pauseRecording: String(localized: "Pause recording shortcut")
        case .addMarker: String(localized: "Add marker shortcut")
        case .muteMicrophone: String(localized: "Mute microphone shortcut")
        }
    }

    /// What a press does, named as the menus name it.
    func action(bundle: Bundle = .main) -> String {
        switch self {
        case .recording: String(localized: "Start or Stop Recording", bundle: bundle)
        case .liveCaptions: String(localized: "Toggle Live Captions", bundle: bundle)
        case .scratchpad: String(localized: "Show or Hide Scratchpad", bundle: bundle)
        case .pauseRecording: String(localized: "Pause or Resume Recording", bundle: bundle)
        case .addMarker: String(localized: "Add Marker", bundle: bundle)
        case .muteMicrophone: String(localized: "Mute or Unmute Microphone", bundle: bundle)
        }
    }

    @MainActor
    func setting(in model: AppModel) -> Setting {
        Setting(
            enabled: model.settings[keyPath: enabledPath],
            keyCode: model.settings[keyPath: keyCodePath],
            modifiers: Self.flags(model.settings[keyPath: modifiersPath])
        )
    }

    /// Switched on with a key, and for a take's shortcut, a take capturing now.
    @MainActor
    func isLive(in model: AppModel) -> Bool {
        let setting = setting(in: model)
        guard setting.enabled, setting.keyCode != Self.noKey else { return false }
        return !needsTake || model.recording?.isCapturing == true
    }

    static func flags(_ rawValue: Int) -> NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: UInt(rawValue)).intersection(.deviceIndependentFlagsMask)
    }

    /// A take's shortcut does what its item in the Recording menu does.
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
        case .pauseRecording:
            TakeRemote.togglePause(model)
        case .addMarker:
            TakeRemote.addMarker(model)
        case .muteMicrophone:
            TakeRemote.toggleMicMute(model)
        }
    }
}
