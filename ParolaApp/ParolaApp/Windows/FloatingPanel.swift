import AppKit
import SwiftUI

/// The one panel the floating surfaces share: `.hud` for the dictation HUD and the take pill, `.overlay` for the captions, `.utility` for the Scratchpad and the Live Transcript.
final class FloatingPanel: NSPanel {
    enum Kind {
        case hud
        case overlay
        case utility

        fileprivate var styleMask: NSWindow.StyleMask {
            switch self {
            case .hud: [.nonactivatingPanel, .borderless]
            case .overlay: [.nonactivatingPanel, .borderless, .resizable]
            case .utility: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel, .utilityWindow]
            }
        }
    }

    let kind: Kind
    private let presence = FloatingPresence()
    /// A right-click or Control-click anywhere on the panel, with where it landed on screen. The panel stays non-key.
    var onSecondaryClick: ((NSPoint) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if let onSecondaryClick, Self.isSecondaryClick(event) {
            onSecondaryClick(convertPoint(toScreen: event.locationInWindow))
            return
        }
        super.sendEvent(event)
    }

    static func isSecondaryClick(_ event: NSEvent) -> Bool {
        event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
    }

    /// SwiftUI content never hands a background drag to AppKit, so the face's own drag gesture follows this.
    override var isMovableByWindowBackground: Bool {
        didSet { presence.isMovable = isMovableByWindowBackground }
    }

    static var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// A unit-test host orders its panels in, since the controllers read `isVisible`, but keeps them clear and click-through so none reaches the screen.
    static let staysClear = TestHostSandbox.isTestHost(ProcessInfo.processInfo.environment)

    private static let shownAlpha: CGFloat = staysClear ? 0 : 1

    /// A localized `title` names the panel in the Window menu and to VoiceOver; `autosaveName` remembers where the user left it.
    init(kind: Kind, contentRect: NSRect, title: String = "", autosaveName: String? = nil) {
        self.kind = kind
        super.init(contentRect: contentRect, styleMask: kind.styleMask, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .floating
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        allowsToolTipsWhenApplicationIsInactive = true
        ignoresMouseEvents = Self.staysClear
        collectionBehavior = kind == .utility
            ? [.canJoinAllSpaces, .stationary]
            : [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        switch kind {
        case .hud, .overlay:
            self.title = title
            isMovableByWindowBackground = true
            isOpaque = false
            backgroundColor = .clear
            hasShadow = true
            if kind == .overlay { appearance = NSAppearance(named: .darkAqua) }
        case .utility:
            self.title = title
            titlebarAppearsTransparent = true
            titleVisibility = .hidden
        }
        presence.isMovable = isMovableByWindowBackground
        if let autosaveName {
            let restored = WindowFrameMemory.restoreAndKeep(self, as: autosaveName)
            if !restored && kind == .utility { center() }
        }
    }

    /// The panel's content. A HUD keeps its frame to whoever places it, so SwiftUI never resizes the panel under that.
    func host<Content: View>(_ rootView: Content) {
        let hosting = NSHostingView(rootView: rootView.modifier(FloatingDrag()).environment(presence))
        if kind == .hud { hosting.sizingOptions = [] }
        let tracking = AlwaysTracking(frame: hosting.bounds)
        tracking.autoresizingMask = [.width, .height]
        hosting.addSubview(tracking)
        contentView = hosting
    }

    /// A utility panel is made key unless `makingKey` is off; a HUD or overlay never is.
    func show(makingKey: Bool = true) {
        let reduce = Self.reducesMotion
        if !isVisible { alphaValue = 0 }
        if kind == .utility, makingKey { makeKeyAndOrderFront(nil) } else { orderFrontRegardless() }
        presence.isShown = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduce ? 0.12 : 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = Self.shownAlpha
        }
    }

    func hide() {
        guard isVisible else { return }
        presence.isShown = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.reducesMotion ? 0.12 : 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.presence.isShown else { return }
                self.orderOut(nil)
                self.alphaValue = Self.shownAlpha
            }
        }
    }

    /// `completion` runs once the frame has settled, at once when nothing animates.
    func setFrame(_ frame: NSRect, animated: Bool, completion: (@MainActor () -> Void)? = nil) {
        guard animated, isVisible, !Self.reducesMotion else {
            setFrame(frame, display: true)
            completion?()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DS.Motion.floatResizeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setFrame(frame, display: true)
        } completionHandler: {
            MainActor.assumeIsolated {
                self.invalidateShadow()
                completion?()
            }
        }
    }
}

/// A floating panel shows while another app is in front, where SwiftUI's `.onHover` hears nothing until the window holds a tracking area that is always active.
private final class AlwaysTracking: NSView {
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func mouseEntered(with event: NSEvent) {}
    override func mouseExited(with event: NSEvent) {}
}

/// Whether the panel is up, for the face inside it to scale in and out with, and whether a drag on the face moves it.
@MainActor
@Observable
final class FloatingPresence {
    var isShown = false
    var isMovable = false
}

extension View {
    /// Scales a floating face from 0.94 as its panel appears; a cross-fade alone under Reduce Motion.
    func floatingFace(anchor: UnitPoint = .center) -> some View {
        modifier(FloatingFace(anchor: anchor))
    }
}

/// A press on one of the face's buttons still clicks it; one that travels moves the panel.
private struct FloatingDrag: ViewModifier {
    @Environment(FloatingPresence.self) private var presence: FloatingPresence?

    func body(content: Content) -> some View {
        content
            .gesture(WindowDragGesture(), isEnabled: presence?.isMovable ?? false)
            .allowsWindowActivationEvents(presence?.isMovable ?? false)
    }
}

private struct FloatingFace: ViewModifier {
    let anchor: UnitPoint

    @Environment(FloatingPresence.self) private var presence: FloatingPresence?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shown = presence?.isShown ?? true
        content
            .scaleEffect(reduceMotion || shown ? 1 : 0.94, anchor: anchor)
            .animation(reduceMotion ? nil : DS.Motion.floatIn, value: shown)
    }
}

/// Window frames AppKit remembers in the app's defaults domain; a unit-test host and a `--test-mode` sandbox share that domain with the real app, so they neither read nor write it.
@MainActor
enum WindowFrameMemory {
    static let disabled = isOff(
        environment: ProcessInfo.processInfo.environment, arguments: CommandLine.arguments
    )

    nonisolated static func isOff(environment: [String: String], arguments: [String]) -> Bool {
        #if DEBUG
        TestHostSandbox.isTestHost(environment) || arguments.contains("--test-mode")
        #else
        TestHostSandbox.isTestHost(environment)
        #endif
    }

    static func restoreAndKeep(_ window: NSWindow, as name: String) -> Bool {
        guard !disabled else { return false }
        let restored = window.setFrameUsingName(name)
        window.setFrameAutosaveName(name)
        return restored
    }

    static func hasSavedFrame(named name: String) -> Bool {
        !disabled && UserDefaults.standard.string(forKey: "NSWindow Frame \(name)") != nil
    }
}
