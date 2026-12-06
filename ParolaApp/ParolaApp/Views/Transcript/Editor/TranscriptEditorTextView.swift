import AppKit
import ParolaCore
import SwiftUI

struct TranscriptEditorDecor {
    struct ChapterLine {
        let id: Chapter.ID
        let title: String
        let time: String?
    }

    var chapters: [ChapterLine] = []
    var label: String?
    var labelColor: NSColor = .labelColor
    var time: String?
    var showsLine = false
    var starOffsets: [Int] = []
    var look: Look

    struct Look: Equatable {
        let style: TranscriptEditorStyle
        let primary: NSColor
        let secondary: NSColor
        let star: NSColor
        let highlight: NSColor
    }

    struct Geometry {
        var chapterTitles: [CGRect] = []
        var chapterTimes: [CGRect?] = []
        var name: CGRect?
        var time: CGRect?
    }

    static let starGutter: CGFloat = 22
    static let headingGap: CGFloat = DS.Spacing.small

    func geometry(textTop: CGFloat, width: CGFloat) -> Geometry {
        let style = look.style
        var geometry = Geometry()
        var stackBottom = textTop
        if showsLine {
            let top = textTop - style.tight - style.labelLine
            stackBottom = top
            var x: CGFloat = 0
            if let label {
                let size = Self.size(label, font: style.labelFont, width: width)
                geometry.name = CGRect(x: 0, y: top, width: size.width, height: style.labelLine)
                x = size.width + Self.headingGap
            }
            if let time {
                let size = Self.size(time, font: style.timeFont, width: max(width - x, 0))
                let drop = style.labelFont.ascender - style.timeFont.ascender
                geometry.time = CGRect(x: x, y: top + drop, width: size.width, height: Self.lineHeight(style.timeFont))
            }
        }
        let count = CGFloat(chapters.count)
        for (index, chapter) in chapters.enumerated() {
            let top = stackBottom - (count - CGFloat(index)) * style.chapterBlock + style.turnGap
            let size = Self.size(chapter.title, font: style.chapterFont, width: width)
            geometry.chapterTitles.append(CGRect(x: 0, y: top, width: size.width, height: style.chapterLine))
            if let time = chapter.time {
                let x = size.width + Self.headingGap
                let drop = style.chapterFont.ascender - style.timeFont.ascender
                let timeSize = Self.size(time, font: style.timeFont, width: max(width - x, 0))
                geometry.chapterTimes.append(CGRect(x: x, y: top + drop, width: timeSize.width, height: Self.lineHeight(style.timeFont)))
            } else {
                geometry.chapterTimes.append(nil)
            }
        }
        return geometry
    }

    func draw(textTop: CGFloat, width: CGFloat) {
        let geometry = geometry(textTop: textTop, width: width)
        let style = look.style
        for (index, chapter) in chapters.enumerated() {
            Self.draw(chapter.title, in: geometry.chapterTitles[index], font: style.chapterFont, color: look.primary)
            if let time = chapter.time, let rect = geometry.chapterTimes[index] {
                Self.draw(time, in: rect, font: style.timeFont, color: look.secondary)
            }
        }
        if let label, let rect = geometry.name { Self.draw(label, in: rect, font: style.labelFont, color: labelColor) }
        if let time, let rect = geometry.time { Self.draw(time, in: rect, font: style.timeFont, color: look.secondary) }
    }

    func drawStar(lineTop: CGFloat, lineHeight: CGFloat) {
        let font = NSFont.systemFont(ofSize: look.style.timeFont.pointSize)
        let star = "★" as NSString
        let size = star.size(withAttributes: [.font: font])
        let top = lineTop + max((min(lineHeight, look.style.textLine) - size.height) / 2, 0)
        star.draw(at: CGPoint(x: -Self.starGutter + (Self.starGutter - size.width) / 2 - 4, y: top), withAttributes: [
            .font: font, .foregroundColor: look.star,
        ])
    }

    private static func size(_ string: String, font: NSFont, width: CGFloat) -> CGSize {
        let size = (string as NSString).size(withAttributes: [.font: font])
        return CGSize(width: min(ceil(size.width), max(width, 0)), height: ceil(size.height))
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat {
        TranscriptEditorStyle.lineHeight(font)
    }

    private static func draw(_ string: String, in rect: CGRect, font: NSFont, color: NSColor) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        (string as NSString).draw(
            with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        )
    }
}

final class TranscriptEditorFragment: NSTextLayoutFragment {
    nonisolated(unsafe) var decor: TranscriptEditorDecor?

    var textTop: CGFloat { textLineFragments.first?.typographicBounds.minY ?? 0 }

    override var renderingSurfaceBounds: CGRect {
        let bounds = super.renderingSurfaceBounds
        guard let decor else { return bounds }
        let band = decor.look.style.spacingBand
        return bounds.union(CGRect(
            x: -TranscriptEditorDecor.starGutter, y: textTop - band,
            width: layoutFragmentFrame.width + TranscriptEditorDecor.starGutter, height: layoutFragmentFrame.height + band
        ))
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        super.draw(at: point, in: context)
        guard let decor else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        decor.draw(textTop: textTop, width: layoutFragmentFrame.width)
        for offset in decor.starOffsets {
            guard let line = textLineFragments.first(where: { NSLocationInRange(offset, $0.characterRange) }) else { continue }
            decor.drawStar(lineTop: line.typographicBounds.minY, lineHeight: line.typographicBounds.height)
        }
        context.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
    }
}

extension TranscriptEditorStyle {
    var spacingBand: CGFloat { turnGap + 4 * chapterBlock + labelLine + tight }
}

enum TranscriptEditorHeadingHit: Equatable {
    case speaker(label: String, rect: CGRect)
    case turnTime(segmentID: TranscriptSegment.ID)
    case chapterTime(Chapter.ID)
}

struct TranscriptEditorHandlers {
    var heading: (TranscriptEditorHeadingHit) -> Void = { _ in }
    var seek: (TranscriptSegment.ID) -> Void = { _ in }
    var menu: (TranscriptTextMenuContext, TranscriptSegment.ID?) -> [[MenuActionItem]] = { _, _ in [] }
}

final class TranscriptEditorTextView: NSTextView {
    var handlers = TranscriptEditorHandlers()
    var endBurst: (TranscriptEditorBurst.End) -> Void = { _ in }
    var burstIsOpen: () -> Bool = { false }

    var columnWidth: CGFloat = 600 {
        didSet { if columnWidth != oldValue { placeColumn() } }
    }

    var topInset: CGFloat = DS.Spacing.large {
        didSet { if topInset != oldValue { placeColumn() } }
    }

    static func make() -> TranscriptEditorTextView {
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        let layout = NSTextLayoutManager()
        layout.textContainer = container
        let content = NSTextContentStorage()
        content.addTextLayoutManager(layout)
        content.primaryTextLayoutManager = layout
        let view = TranscriptEditorTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), textContainer: container)
        view.isEditable = true
        view.isSelectable = true
        view.isRichText = false
        view.importsGraphics = false
        view.drawsBackground = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.minSize = NSSize(width: 0, height: 0)
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.usesFindPanel = false
        view.usesFontPanel = false
        view.usesRuler = false
        view.allowsUndo = false
        view.writingToolsBehavior = .none
        view.enabledTextCheckingTypes = 0
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.smartInsertDeleteEnabled = false
        view.setAccessibilityLabel(String(localized: "Transcript Text"))
        return view
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged { placeColumn() }
    }

    private func placeColumn() {
        let side = max(DS.Spacing.large + TranscriptEditorDecor.starGutter, ((bounds.width - columnWidth) / 2).rounded(.down))
        let inset = NSSize(width: side, height: topInset)
        if textContainerInset != inset { textContainerInset = inset }
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [] }

    // MARK: - Editing

    override func insertNewline(_ sender: Any?) {}
    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) {}
    override func insertParagraphSeparator(_ sender: Any?) {}
    override func insertLineBreak(_ sender: Any?) {}
    override func paste(_ sender: Any?) {}
    override func pasteAsPlainText(_ sender: Any?) {}
    override func pasteAsRichText(_ sender: Any?) {}
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool { false }

    override func cut(_ sender: Any?) {
        guard keepSelectionInParagraph() else { return }
        copy(sender)
        super.delete(sender)
        endBurst(.cut)
    }

    override func delete(_ sender: Any?) {
        guard keepSelectionInParagraph() else { return }
        super.delete(sender)
    }

    override func deleteBackward(_ sender: Any?) {
        guard keepSelectionInParagraph() else { return }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        guard keepSelectionInParagraph() else { return }
        super.deleteForward(sender)
    }

    private func keepSelectionInParagraph() -> Bool {
        let selection = selectedRange()
        guard selection.length > 0, let storage = textStorage else { return true }
        let string = storage.string as NSString
        let newline = string.rangeOfCharacter(from: .newlines, options: [], range: selection)
        guard newline.location != NSNotFound else { return true }
        let kept = NSRange(location: selection.location, length: newline.location - selection.location)
        guard kept.length > 0 else { return false }
        setSelectedRange(kept)
        return true
    }

    override func resignFirstResponder() -> Bool {
        endBurst(.resignedKey)
        return super.resignFirstResponder()
    }

    @objc func undo(_ sender: Any?) {
        endBurst(.undo)
        undoManager?.undo()
    }

    @objc func redo(_ sender: Any?) {
        endBurst(.undo)
        undoManager?.redo()
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard let undoManager, item.action == #selector(undo(_:)) || item.action == #selector(redo(_:)) else {
            return super.validateUserInterfaceItem(item)
        }
        let open = burstIsOpen()
        if item.action == #selector(undo(_:)) {
            (item as? NSMenuItem)?.title = open
                ? undoManager.undoMenuTitle(forUndoActionName: String(localized: "Typing")) : undoManager.undoMenuItemTitle
            return open || undoManager.canUndo
        }
        (item as? NSMenuItem)?.title = open ? undoManager.redoMenuTitle(forUndoActionName: "") : undoManager.redoMenuItemTitle
        return !open && undoManager.canRedo
    }

    override func copy(_ sender: Any?) {
        let selection = selectedRange()
        guard selection.length > 0, let storage = textStorage, NSMaxRange(selection) <= storage.length else { return }
        TranscriptPasteboard.write((storage.string as NSString).substring(with: selection))
    }

    // MARK: - Clicks

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 1, let hit = headingHit(at: point) {
            takeMouseUp()
            handlers.heading(hit)
            return
        }
        if event.clickCount == 1, event.modifierFlags.contains(.option), let id = segmentID(atCharacter: characterIndexForInsertion(at: point)) {
            takeMouseUp()
            handlers.seek(id)
            return
        }
        super.mouseDown(with: event)
    }

    // Follows the click to its mouse-up, so the text's own tracking never selects from it.
    private func takeMouseUp() {
        window?.trackEvents(
            matching: [.leftMouseUp, .leftMouseDragged], timeout: NSEvent.foreverDuration, mode: .eventTracking
        ) { next, stop in
            if next?.type != .leftMouseDragged { stop.pointee = true }
        }
    }

    func segmentID(atCharacter index: Int) -> TranscriptSegment.ID? {
        guard let storage = textStorage, storage.length > 0 else { return nil }
        let clamped = min(max(index, 0), storage.length - 1)
        return storage.attribute(.parolaSegment, at: clamped, effectiveRange: nil) as? TranscriptSegment.ID
    }

    func headingHit(at point: CGPoint) -> TranscriptEditorHeadingHit? {
        guard let layout = textLayoutManager, let storage = textStorage, storage.length > 0 else { return nil }
        let origin = textContainerOrigin
        let inContainer = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        let fragment = (layout.textLayoutFragment(for: inContainer)
            ?? (inContainer.y < 0 ? layout.textLayoutFragment(for: layout.documentRange.location) : nil))
            as? TranscriptEditorFragment
        guard let fragment, let decor = fragment.decor else { return nil }
        let frame = fragment.layoutFragmentFrame
        let local = CGPoint(x: inContainer.x - frame.minX, y: inContainer.y - frame.minY)
        let geometry = decor.geometry(textTop: fragment.textTop, width: frame.width)
        let start = layout.offset(from: layout.documentRange.location, to: fragment.rangeInElement.location)
        guard start >= 0, start < storage.length else { return nil }
        if let name = geometry.name, name.contains(local),
           let label = storage.attribute(.parolaSpeaker, at: start, effectiveRange: nil) as? String {
            let rect = name.offsetBy(dx: frame.minX + origin.x, dy: frame.minY + origin.y)
            return .speaker(label: label, rect: rect)
        }
        if let time = geometry.time, time.contains(local), let id = segmentID(atCharacter: start) {
            return .turnTime(segmentID: id)
        }
        for (index, rect) in geometry.chapterTimes.enumerated() {
            if let rect, rect.contains(local) { return .chapterTime(decor.chapters[index].id) }
        }
        return nil
    }

    // MARK: - Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        let selection = selectedRange()
        let inSelection = selection.length > 0 && NSLocationInRange(index, selection)
        if !inSelection { setSelectedRange(NSRange(location: index, length: 0)) }
        let at = inSelection ? selection.location : index
        let id = segmentID(atCharacter: at)
        let selected = selectedText
        let context = TranscriptTextMenuContext(
            selectedText: selected,
            link: id.flatMap { URL(string: "parola-seek://\($0)") },
            lookUp: selected == nil ? nil : { [weak self] in self?.lookUpSelection() }
        )
        let groups = handlers.menu(context, id)
        guard groups.contains(where: { !$0.isEmpty }) else { return nil }
        let menu = NSHostingMenu(rootView: MenuActionGroups(groups: groups).menuIcons())
        menu.allowsContextMenuPlugIns = false
        menu.automaticallyInsertsWritingToolsItems = false
        return menu
    }

    var selectedText: String? {
        let selection = selectedRange()
        guard selection.length > 0, let storage = textStorage, NSMaxRange(selection) <= storage.length else { return nil }
        return (storage.string as NSString).substring(with: selection)
    }

    private func lookUpSelection() {
        let selection = selectedRange()
        guard selection.length > 0 else { return }
        showDefinition(for: nil, range: selection, options: nil, baselineOriginProvider: nil)
    }
}
