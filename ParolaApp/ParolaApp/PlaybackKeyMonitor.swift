import AppKit

enum PlaybackKeyAction: Equatable {
    case togglePlayPause
    case skipBack
    case skipForward
    case fasterPlayback
    case slowerPlayback
    case toggleTakePause
    case toggleReading
    case previousSentence
    case skipSentence
    case addFlag
    case previousFlag
    case nextFlag
    /// Space held on the Stage: the press toggled the take once, and its repeats end here.
    case swallowRepeat
}

@MainActor
final class PlaybackKeyMonitor {
    private var monitor: Any?
    private weak var model: AppModel?

    nonisolated static func action(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        textInputActive: Bool,
        hasPlayer: Bool,
        stageShowsTake: Bool = false,
        isRepeat: Bool = false,
        focusedControlTakesSpace: Bool = false,
        readingOwnsKeys: Bool = false,
        characters: String? = nil,
        canFlag: Bool = false
    ) -> PlaybackKeyAction? {
        guard !textInputActive else { return nil }
        let relevant = modifiers.intersection([.command, .option, .control, .shift])
        // A transcript loaded before the take keeps its player; on the Stage, Space belongs to the take or a focused control.
        if stageShowsTake, keyCode == 49, relevant.isEmpty {
            guard !focusedControlTakesSpace else { return nil }
            return isRepeat ? .swallowRepeat : .toggleTakePause
        }
        if readingOwnsKeys {
            switch (keyCode, relevant) {
            case (49, []): return isRepeat ? .swallowRepeat : .toggleReading
            case (123, [.command]): return .previousSentence
            case (124, [.command]): return .skipSentence
            default: break
            }
        }
        guard hasPlayer else { return nil }
        if !stageShowsTake, let speed = speedAction(characters: characters, modifiers: relevant) { return speed }
        if !stageShowsTake, isFlagKey(characters: characters, modifiers: relevant) {
            guard canFlag else { return nil }
            return isRepeat ? .swallowRepeat : .addFlag
        }
        switch (keyCode, relevant) {
        case (49, []): return .togglePlayPause
        case (123, [.command]): return .skipBack
        case (124, [.command]): return .skipForward
        case (123, [.command, .option]): return .previousFlag
        case (124, [.command, .option]): return .nextFlag
        default: return nil
        }
    }

    /// M by what it types, as `<` and `>` are read.
    nonisolated private static func isFlagKey(characters: String?, modifiers: NSEvent.ModifierFlags) -> Bool {
        modifiers.isEmpty && characters?.lowercased() == "m"
    }

    /// `<` and `>` by what they type, since the keys that make them differ between layouts.
    nonisolated private static func speedAction(characters: String?, modifiers: NSEvent.ModifierFlags) -> PlaybackKeyAction? {
        guard modifiers.subtracting(.shift).isEmpty else { return nil }
        switch characters {
        case ">": return .fasterPlayback
        case "<": return .slowerPlayback
        default: return nil
        }
    }

    /// A key press in one of Parola's windows; true when it was used up here.
    static func handle(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        isRepeat: Bool = false,
        characters: String? = nil,
        firstResponder: NSResponder?,
        inMainWindow: Bool,
        model: AppModel
    ) -> Bool {
        guard let action = Self.action(
            keyCode: keyCode,
            modifiers: modifiers,
            textInputActive: (firstResponder as? NSTextView)?.isEditable == true,
            hasPlayer: model.keyWindowPlayback.player != nil,
            stageShowsTake: inMainWindow && stageShowsTake(model),
            isRepeat: isRepeat,
            focusedControlTakesSpace: takesSpace(firstResponder),
            readingOwnsKeys: model.readAloud.readingOwnsKeys,
            characters: characters,
            canFlag: inMainWindow && model.keyViewerSession == nil && model.canAddFlags && model.mainTranscriptCommandsEnabled
        ) else { return false }
        switch action {
        case .togglePlayPause: model.keyWindowPlayback.togglePlayPause()
        case .skipBack: model.keyWindowPlayback.skip(by: PlaybackSkip.back.seconds)
        case .skipForward: model.keyWindowPlayback.skip(by: PlaybackSkip.forward.seconds)
        case .fasterPlayback: model.keyWindowPlayback.stepRate(faster: true)
        case .slowerPlayback: model.keyWindowPlayback.stepRate(faster: false)
        case .toggleTakePause: StageControls.togglePause(model)
        case .toggleReading: Task { await model.toggleReading() }
        case .previousSentence: Task { await model.skipReading(by: -1) }
        case .skipSentence: Task { await model.skipReading(by: 1) }
        case .addFlag: model.addFlagAtPlayhead()
        case .previousFlag: model.jumpToFlag(forward: false)
        case .nextFlag: model.jumpToFlag(forward: true)
        case .swallowRepeat: break
        }
        return true
    }

    /// The keys the Playback menu shows, Space, ⌘←, ⌘→, `<`, `>`, M, ⌥⌘← and ⌥⌘→; the monitor owns them, so the menu's key equivalents never fire.
    nonisolated static func isMenuKey(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String? = nil) -> Bool {
        let relevant = modifiers.intersection([.command, .option, .control, .shift])
        if speedAction(characters: characters, modifiers: relevant) != nil { return true }
        if isFlagKey(characters: characters, modifiers: relevant) { return true }
        switch (keyCode, relevant) {
        case (49, []), (123, [.command]), (124, [.command]), (123, [.command, .option]), (124, [.command, .option]): return true
        default: return false
        }
    }

    /// The event to pass on, or nil when it was used here or handed straight to its window past the menu.
    static func route(_ event: NSEvent, window: NSWindow?, model: AppModel) -> NSEvent? {
        // A reading in progress keeps Space in full screen too, through the same handler as everywhere else.
        if window is FullscreenVideoWindow, !(model.readAloud.readingOwnsKeys && event.keyCode == 49) {
            return FullscreenVideoKeys.handle(event, model: model) ? nil : event
        }
        let used = handle(
            keyCode: event.keyCode,
            modifiers: event.modifierFlags,
            isRepeat: event.isARepeat,
            characters: event.characters,
            firstResponder: window?.firstResponder,
            inMainWindow: window != nil && window === model.mainWindow,
            model: model
        )
        if used { return nil }
        guard let window, isMenuKey(keyCode: event.keyCode, modifiers: event.modifierFlags, characters: event.characters) else {
            return event
        }
        window.sendEvent(event)
        return nil
    }

    /// A control with keyboard focus that Space presses, as Full Keyboard Access gives one.
    static func takesSpace(_ responder: NSResponder?) -> Bool {
        if responder is NSButton || responder is NSSegmentedControl { return true }
        // SwiftUI's stand-in in the key view loop for whichever of its controls has focus (macOS 26 and 27).
        return responder.map { String(describing: type(of: $0)) == "KeyViewProxy" } ?? false
    }

    /// Whenever the Stage shows its take, from the count-in through its transcription: the Stage owns Space all that time.
    static func stageShowsTake(_ model: AppModel) -> Bool {
        ContentRoutes.stageIsUp(model)
    }

    func bind(_ model: AppModel) {
        guard monitor == nil else { return }
        self.model = model
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let model = self?.model else { return event }
            return Self.route(event, window: event.window ?? NSApp.keyWindow, model: model)
        }
    }
}
