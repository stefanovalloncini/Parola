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

    private static func size(for context: Context) -> NSSize {
        let cardWidth = cardWidth(for: context.style)
        if context.failedMessageVisible {
            // The minimal dot borrows the near-field card: alone it can't say why.
            let usual: CGFloat = context.style == .overlay ? 84 : 96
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
