import AppKit
import Foundation

/// Puts the dictation HUD where its style places it, or where the user dragged it, per style, as the recording pill remembers its spot.
@MainActor
final class DictationHUDPositioner {
    nonisolated static let spotsKey = SettingKey.dictationHUDSpots.rawValue

    private let defaults: UserDefaults
    private let screens: @MainActor () -> [NSRect]
    private var style: DictationIndicatorStyle = .nearField
    private var placing = 0
    private var followedScreen = NSRect.zero
    /// Set by a drag onto another display than the followed one, until the followed one changes.
    private var staysOnSpot = false
    /// An answer's place, kept until the panel shows something else, the caret it was picked for is known, or the recording pill comes or goes.
    private var answer: (room: DictationHUDPlacement.AnswerRoom, anchor: FieldAnchor?, clearsPill: Bool)?
    private weak var observed: NSWindow?
    private var moveObserver: (any NSObjectProtocol)?

    init(defaults: UserDefaults, screens: @escaping @MainActor () -> [NSRect] = { NSScreen.screens.map(\.frame) }) {
        self.defaults = defaults
        self.screens = screens
    }

    isolated deinit {
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
    }

    func place(_ panel: NSWindow, _ context: DictationHUDPlacement.Context, animate: Bool = false) {
        watch(panel)
        if !context.answers || context.style != style { answer = nil }
        style = context.style
        if context.screenFrame != followedScreen {
            followedScreen = context.screenFrame
            staysOnSpot = false
        }
        // Near-field follows the field it types into, so a drag would only snap back.
        panel.isMovableByWindowBackground = context.style != .nearField
        let frame = context.answers
            ? answerRoom(context).frame(height: DictationHUDPlacement.size(for: context).height)
            : DictationHUDPlacement.frame(context, spot: spot(for: context.style), screens: screens(), staysOnSpot: staysOnSpot)
        guard panel.frame != frame else { return }
        guard animate, let floating = panel as? FloatingPanel else {
            placing += 1
            panel.setFrame(frame, display: true)
            placing -= 1
            return
        }
        placing += 1
        floating.setFrame(frame, animated: animate && Self.animates(from: panel.frame, to: frame)) { [weak self] in
            self?.placing -= 1
        }
    }

    private func answerRoom(_ context: DictationHUDPlacement.Context) -> DictationHUDPlacement.AnswerRoom {
        let clearsPill = context.recordingPill != nil
        if let answer, answer.anchor == context.anchor, answer.clearsPill == clearsPill { return answer.room }
        let room = DictationHUDPlacement.answerRoom(context, spot: spot(for: context.style), screens: screens(), staysOnSpot: staysOnSpot)
        answer = (room, context.anchor, clearsPill)
        return room
    }

    /// Whether the HUD was last placed for this display.
    func follows(_ screenFrame: NSRect) -> Bool { followedScreen == screenFrame }

    /// A resize always glides; a move glides only when short, so a near-field HUD following its field never lags a long jump.
    static func animates(from old: NSRect, to new: NSRect) -> Bool {
        old.size != new.size || hypot(new.origin.x - old.origin.x, new.origin.y - old.origin.y) <= 120
    }

    private func watch(_ panel: NSWindow) {
        guard observed !== panel else { return }
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
        observed = panel
        // No queue: the move is handled as it's posted, while `placing` still tells our own moves from a drag.
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: panel, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.moved() }
        }
    }

    private func moved() {
        guard placing == 0, let frame = observed?.frame, style != .nearField else { return }
        answer?.room.frame = frame
        var spots = storedSpots
        let spot = DictationHUDPlacement.spot(of: frame, style: style)
        spots[style.rawValue] = [spot.x, spot.y]
        staysOnSpot = DictationHUDPlacement.screen(holding: spot, among: screens()) != followedScreen
        defaults.set(spots, for: .dictationHUDSpots)
    }

    private func spot(for style: DictationIndicatorStyle) -> NSPoint? {
        guard let pair = storedSpots[style.rawValue], pair.count == 2 else { return nil }
        return NSPoint(x: pair[0], y: pair[1])
    }

    private var storedSpots: [String: [Double]] {
        defaults.dictionary(forKey: Self.spotsKey) as? [String: [Double]] ?? [:]
    }
}
