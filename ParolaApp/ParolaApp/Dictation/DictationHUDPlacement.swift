import AppKit

struct FieldAnchor: Equatable {
    enum Source: Equatable {
        case caret
        case field
    }

    var rect: NSRect
    var source: Source
    var screenFrame: NSRect
    var screenVisibleFrame: NSRect
}

enum DictationHUDPlacement {
    struct Context {
        var style: DictationIndicatorStyle
        var hasPartial: Bool
        var failedMessageVisible: Bool
        var listeningCompact: Bool
        var anchor: FieldAnchor?
        var screenFrame: NSRect
        var screenVisibleFrame: NSRect
        var downloading = false
        var nothingHeard = false
        var notch: NSRect?
        /// The height an outcome's text and button need inside the panel; a long reason takes more than the card's usual height.
        var outcomeHeight: CGFloat = 0
        /// The panel shows an answer, placed by `answerRoom`.
        var answers = false
        /// The recording pill while it is up.
        var recordingPill: NSRect?
    }

    /// The camera housing's rectangle in screen coordinates, from the screen's top safe-area inset and the two menu-bar areas either side of it; nil on a screen without one.
    static func notch(safeAreaTop: CGFloat, screenFrame: NSRect, leftArea: NSRect?, rightArea: NSRect?) -> NSRect? {
        guard safeAreaTop > 0, screenFrame != .zero else { return nil }
        let minX = leftArea.map(\.maxX) ?? screenFrame.midX - 100
        let maxX = rightArea.map(\.minX) ?? screenFrame.midX + 100
        guard maxX > minX else { return nil }
        return NSRect(x: minX, y: screenFrame.maxY - safeAreaTop, width: maxX - minX, height: safeAreaTop)
    }

    static func frame(_ context: Context) -> NSRect {
        let size = size(for: context)
        guard context.screenFrame != .zero else {
            return NSRect(origin: .zero, size: size)
        }
        let visible = context.screenVisibleFrame
        let origin: NSPoint
        switch context.style {
        case .nearField, .hidden:
            guard let anchor = context.anchor else {
                origin = overlayOrigin(for: size, in: visible)
                break
            }
            let anchorVisible = anchor.screenVisibleFrame
            var y = anchor.rect.minY - 8 - size.height
            if y < anchorVisible.minY {
                y = anchor.rect.maxY + 8
            }
            y = min(y, anchorVisible.maxY - size.height - 8)
            let x = min(max(anchor.rect.minX, anchorVisible.minX + 8), anchorVisible.maxX - size.width - 8)
            origin = NSPoint(x: x, y: y)
        case .overlay:
            origin = overlayOrigin(for: size, in: visible)
        case .notch:
            if let notch = context.notch {
                origin = NSPoint(x: notch.midX - size.width / 2, y: notch.minY - notchGap - size.height)
            } else {
                origin = NSPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 8)
            }
        case .minimal:
            origin = NSPoint(x: visible.maxX - size.width - 24, y: visible.minY + 24)
        }
        return NSRect(origin: origin, size: size)
    }

    /// The panel sits this far under the camera housing, which puts the face 6 pt under it.
    static let notchGap: CGFloat = 2

    /// The point a dragged HUD keeps while its size changes: the edge its style grows away from.
    static func spot(of frame: NSRect, style: DictationIndicatorStyle) -> NSPoint {
        switch style {
        case .notch: NSPoint(x: frame.midX, y: frame.maxY)
        case .minimal: NSPoint(x: frame.maxX, y: frame.minY)
        case .nearField, .overlay, .hidden: NSPoint(x: frame.midX, y: frame.minY)
        }
    }

    static func screen(holding spot: NSPoint, among screens: [NSRect]) -> NSRect? {
        screens.first { $0.insetBy(dx: -1, dy: -1).contains(spot) }
    }

    /// Where the user dragged the HUD, at the size its state needs; the style's place when there is no spot, or its screen is gone.
    /// On another screen than the spot's it takes the same relative place there, unless it `staysOnSpot`.
    static func frame(_ context: Context, spot: NSPoint?, screens: [NSRect], staysOnSpot: Bool = false) -> NSRect {
        let placed = frame(context)
        guard context.style.drawn != .nearField, var spot, let home = screen(holding: spot, among: screens) else { return placed }
        let screen = staysOnSpot || context.screenFrame == .zero ? home : context.screenFrame
        if screen != home {
            spot.x = screen.minX + (spot.x - home.minX) / home.width * screen.width
            spot.y = screen.minY + (spot.y - home.minY) / home.height * screen.height
        }
        let size = placed.size
        var origin = switch context.style {
        case .notch: NSPoint(x: spot.x - size.width / 2, y: spot.y - size.height)
        case .minimal: NSPoint(x: spot.x - size.width, y: spot.y)
        case .nearField, .overlay, .hidden: NSPoint(x: spot.x - size.width / 2, y: spot.y)
        }
        origin.x = min(max(origin.x, screen.minX), screen.maxX - size.width)
        origin.y = min(max(origin.y, screen.minY), screen.maxY - size.height)
        return NSRect(origin: origin, size: size)
    }

    /// Bottom centre of the visible screen, 100 pt up: the overlay's spot.
    static func overlayOrigin(for size: NSSize, in visible: NSRect) -> NSPoint {
        NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 100)
    }

    /// The overlay's height with words in it, the most it grows to.
    static let overlayTallestHeight: CGFloat = 156

    /// The recording pill's spot until it is dragged: centred over the overlay at its tallest, so a dictation during a take never covers the pill's Stop.
    static func aboveOverlayOrigin(for size: NSSize, in visible: NSRect) -> NSPoint {
        let overlay = overlayOrigin(for: size, in: visible)
        return NSPoint(x: overlay.x, y: overlay.y + overlayTallestHeight + 12)
    }

    /// The panel's width with words, a note or an outcome in it.
    static func cardWidth(for style: DictationIndicatorStyle) -> CGFloat { style == .overlay ? 380 : 360 }

    /// An answer's card at its tallest: eight lines drawn as a list, with the question, the buttons and the margins.
    static let answerTallestHeight: CGFloat = 300
    /// The question over one line.
    static let answerShortestHeight: CGFloat = 72
    private static let answerGap: CGFloat = 8

    /// Where an answer's card may grow. It is picked once for the card at its tallest, so the words neither push it across the caret nor over the recording pill.
    struct AnswerRoom: Equatable {
        var frame: NSRect
        /// The card's top stays where it is, else its bottom.
        var growsDown: Bool

        func frame(height: CGFloat) -> NSRect {
            NSRect(x: frame.minX, y: growsDown ? frame.maxY - height : frame.minY, width: frame.width, height: height)
        }
    }

    /// Near-field takes the caret's side with room for the tallest card; every other style its usual place. A card that would reach the recording pill goes above it, else below or beside it.
    static func answerRoom(_ context: Context, spot: NSPoint?, screens: [NSRect], staysOnSpot: Bool = false) -> AnswerRoom {
        var tallest = context
        tallest.outcomeHeight = answerTallestHeight - 2 * DS.Spacing.tight
        let placed = frame(tallest, spot: spot, screens: screens, staysOnSpot: staysOnSpot)
        let anchor = context.style.drawn == .nearField ? context.anchor : nil
        let visible = anchor?.screenVisibleFrame ?? context.screenVisibleFrame
        let bounds = visible.intersects(placed) ? visible : screens.first { $0.intersects(placed) } ?? visible
        let rooms = anchor.map { sides(of: $0, for: placed) } ?? [AnswerRoom(frame: placed, growsDown: context.style == .notch)]
        guard let pill = context.recordingPill else { return rooms[0] }
        var options = rooms
        if anchor == nil { options += rooms.flatMap { overAndUnder(pill, $0) } }
        options += rooms.flatMap { beside(pill, $0) }
        let reach = pill.insetBy(dx: 1 - answerGap, dy: 1 - answerGap)
        let clear = options.first { room in
            !room.frame.intersects(reach) && (rooms.contains(room) || bounds.contains(room.frame))
        }
        return clear ?? rooms[0]
    }

    /// Under and over the caret, as far as the tallest card fits; with room on neither side the larger one, and inside a field that fills the screen the place a failure takes.
    private static func sides(of anchor: FieldAnchor, for placed: NSRect) -> [AnswerRoom] {
        let visible = anchor.screenVisibleFrame
        let under = AnswerRoom(
            frame: NSRect(x: placed.minX, y: anchor.rect.minY - answerGap - placed.height, width: placed.width, height: placed.height),
            growsDown: true
        )
        let over = AnswerRoom(
            frame: NSRect(x: placed.minX, y: anchor.rect.maxY + answerGap, width: placed.width, height: placed.height), growsDown: false
        )
        let fitting = [under, over].filter { visible.contains($0.frame) }
        if !fitting.isEmpty { return fitting }
        let roomUnder = under.frame.maxY - visible.minY, roomOver = visible.maxY - over.frame.minY
        guard max(roomUnder, roomOver) >= 96 else { return [AnswerRoom(frame: placed, growsDown: true)] }
        return [roomUnder >= roomOver ? under : over]
    }

    private static func overAndUnder(_ pill: NSRect, _ room: AnswerRoom) -> [AnswerRoom] {
        [
            AnswerRoom(frame: NSRect(origin: NSPoint(x: room.frame.minX, y: pill.maxY + answerGap), size: room.frame.size), growsDown: false),
            AnswerRoom(
                frame: NSRect(origin: NSPoint(x: room.frame.minX, y: pill.minY - answerGap - room.frame.height), size: room.frame.size),
                growsDown: true
            ),
        ]
    }

    private static func beside(_ pill: NSRect, _ room: AnswerRoom) -> [AnswerRoom] {
        [pill.maxX + answerGap, pill.minX - answerGap - room.frame.width].map { x in
            AnswerRoom(frame: NSRect(origin: NSPoint(x: x, y: room.frame.minY), size: room.frame.size), growsDown: room.growsDown)
        }
    }

    static func size(for context: Context) -> NSSize {
        let cardWidth = cardWidth(for: context.style)
        if context.failedMessageVisible {
            // The minimal dot borrows the near-field card: alone it can't say why.
            let usual: CGFloat = context.answers ? answerShortestHeight : context.style == .overlay ? 84 : 96
            return NSSize(width: cardWidth, height: max(usual, context.outcomeHeight + 2 * DS.Spacing.tight))
        }
        switch context.style {
        case .nearField, .notch, .hidden:
            if context.hasPartial { return NSSize(width: cardWidth, height: 96) }
            return NSSize(width: context.downloading ? 308 : 200, height: 44)
        case .overlay:
            let compactWidth: CGFloat = context.listeningCompact ? 336 : 268
            return NSSize(width: context.hasPartial ? cardWidth : compactWidth, height: context.hasPartial ? overlayTallestHeight : 64)
        case .minimal:
            // "Nothing heard" needs the near-field capsule's room.
            return NSSize(width: context.nothingHeard ? 200 : 44, height: 44)
        }
    }
}
