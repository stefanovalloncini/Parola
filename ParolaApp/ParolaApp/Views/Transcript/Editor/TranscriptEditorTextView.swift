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
    var estimated: [NSRange] = []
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
    /// The reading view keeps room for a chevron behind a name, so the time stands in the same place in both.
    static let chevronRoom: CGFloat = 11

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
                x = size.width + Self.chevronRoom + Self.headingGap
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
    // Set once, in the delegate call that makes the fragment and before TextKit sees it; read only after that.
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
        drawEstimated(decor)
        context.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
    }
}

extension TranscriptEditorFragment {
    fileprivate func drawEstimated(_ decor: TranscriptEditorDecor) {
        guard !decor.estimated.isEmpty else { return }
        let path = NSBezierPath()
        path.lineWidth = 1
        path.setLineDash([1, 2], count: 2, phase: 0)
        for range in decor.estimated {
            for line in textLineFragments {
                let hit = NSIntersectionRange(range, line.characterRange)
                guard hit.length > 0 else { continue }
                let from = line.locationForCharacter(at: hit.location).x
                let to = line.locationForCharacter(at: NSMaxRange(hit)).x
                let y = line.typographicBounds.minY + line.glyphOrigin.y + 2.5
                path.move(to: CGPoint(x: line.typographicBounds.minX + from, y: y))
                path.line(to: CGPoint(x: line.typographicBounds.minX + to, y: y))
            }
        }
        decor.look.secondary.setStroke()
        path.stroke()
    }
}

extension TranscriptEditorStyle {
    var spacingBand: CGFloat { turnGap + 4 * chapterBlock + labelLine + tight }
}

enum TranscriptEditorHeadingHit: Equatable {
    case speaker(label: String, segmentID: TranscriptSegment.ID?, rect: CGRect)
    case turnTime(segmentID: TranscriptSegment.ID)
    case chapterTime(Chapter.ID)
}

struct TranscriptEditorHandlers {
    var heading: (TranscriptEditorHeadingHit) -> Void = { _ in }
    var seek: (TranscriptSegment.ID) -> Void = { _ in }
    var menu: (TranscriptTextMenuContext, TranscriptSegment.ID?, Set<TranscriptSegment.ID>) -> [[MenuActionItem]] = { _, _, _ in [] }
    var copying: TranscriptCopying?
}

final class TranscriptEditorTextView: NSTextView {
    var handlers = TranscriptEditorHandlers()
    var endBurst: (TranscriptEditorBurst.End) -> Void = { _ in }
    var burstIsOpen: () -> Bool = { false }
    var done: () -> Void = {}

    var columnWidth: CGFloat = 600 {
        didSet { if columnWidth != oldValue { placeColumn() } }
    }

    var topInset: CGFloat = DS.Spacing.large {
        didSet { if topInset != oldValue { placeColumn() } }
    }

    static let spellCheckKey = "transcriptEditorChecksSpelling"

    private(set) var defaults: UserDefaults = .standard
    var spellingToggled: (Bool) -> Void = { _ in }
    var estimatedRanges: (NSRange) -> [NSRange] = { _ in [] }
    var turns: () -> [TranscriptEditorTurn] = { [] }

    static func make(defaults: UserDefaults = .standard) -> TranscriptEditorTextView {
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
        view.writingToolsBehavior = .limited
        view.allowedWritingToolsResultOptions = [.plainText]
        view.defaults = defaults
        view.checksSpelling(defaults.bool(forKey: spellCheckKey))
        view.setAccessibilityLabel(String(localized: "Transcript Text"))
        return view
    }

    func checksSpelling(_ on: Bool) {
        isContinuousSpellCheckingEnabled = on
        enabledTextCheckingTypes = on ? NSTextCheckingResult.CheckingType.spelling.rawValue : 0
        isGrammarCheckingEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticTextCompletionEnabled = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        smartInsertDeleteEnabled = false
    }

    override func toggleContinuousSpellChecking(_ sender: Any?) {
        checksSpelling(!isContinuousSpellCheckingEnabled)
        defaults.set(isContinuousSpellCheckingEnabled, forKey: Self.spellCheckKey)
        spellingToggled(isContinuousSpellCheckingEnabled)
    }

    nonisolated private static let lockedChecks: Set<Selector> = [
        #selector(toggleGrammarChecking(_:)), #selector(toggleAutomaticSpellingCorrection(_:)),
        #selector(toggleAutomaticTextReplacement(_:)), #selector(toggleAutomaticTextCompletion(_:)),
        #selector(toggleAutomaticQuoteSubstitution(_:)), #selector(toggleAutomaticDashSubstitution(_:)),
        #selector(toggleAutomaticDataDetection(_:)), #selector(toggleAutomaticLinkDetection(_:)),
        #selector(toggleSmartInsertDelete(_:)),
    ]

    override func responds(to selector: Selector!) -> Bool {
        if let selector, Self.lockedChecks.contains(selector) { return false }
        return super.responds(to: selector)
    }

    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        guard let text = super.accessibilityAttributedString(for: range) else { return nil }
        let hits = estimatedRanges(range).map { NSIntersectionRange($0, range) }.filter { $0.length > 0 }
        guard !hits.isEmpty else { return text }
        let marked = NSMutableAttributedString(attributedString: text)
        let note: [[NSAccessibility.AnnotationAttributeKey: Any]] = [[.label: String(localized: "Approximate timing")]]
        for hit in hits where NSMaxRange(hit) - range.location <= marked.length {
            marked.addAttribute(.accessibilityAnnotationTextAttribute, value: note, range: NSRange(location: hit.location - range.location, length: hit.length))
        }
        return marked
    }

    override func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] {
        [NSAccessibilityCustomRotor(label: String(localized: "Speaker turns"), itemSearchDelegate: self)]
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        let groups = menuGroups(at: selectedRange().location, keepsSelection: true)
        let items = Array(groups.joined())
        guard !items.isEmpty else { return nil }
        let menu = NSHostingMenu(rootView: MenuActionGroups(groups: groups))
        menu.update()
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        guard titles.count == items.count else { return nil }
        return zip(titles, items).compactMap { title, item in
            guard item.isEnabled() else { return nil }
            return NSAccessibilityCustomAction(name: title) {
                item.performFromAccessibility()
                return true
            }
        }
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

    private(set) var pendingEnd: TranscriptEditorBurst.End?
    var pasteboard: NSPasteboard = .general

    override func insertNewline(_ sender: Any?) { insertBreak() }
    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) { insertBreak() }
    override func insertParagraphSeparator(_ sender: Any?) { insertBreak() }
    override func insertLineBreak(_ sender: Any?) { insertBreak() }

    private func insertBreak() {
        endBurst(.caretJump)
        guard let storage = textStorage else { return }
        var range = selectedRange()
        if range.length == 0 { range.location = TranscriptEditorBurst.wordStart(range.location, in: storage.string as NSString) }
        structural(.split) { replace(range, with: "\n", caretAfter: true) }
    }

    override func paste(_ sender: Any?) { pastePlain(from: pasteboard) }
    override func pasteAsPlainText(_ sender: Any?) { pastePlain(from: pasteboard) }
    override func pasteAsRichText(_ sender: Any?) { pastePlain(from: pasteboard) }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        pastePlain(from: pboard)
    }

    @discardableResult
    private func pastePlain(from pboard: NSPasteboard) -> Bool {
        guard let string = handlers.copying?.original(pboard) ?? pboard.string(forType: .string) else { return false }
        let text = TranscriptEditorBurst.pasted(string)
        guard !text.isEmpty else { return false }
        endBurst(.caretJump)
        structural(.paste) { replace(selectedRange(), with: text, caretAfter: true) }
        return true
    }

    private func structural(_ end: TranscriptEditorBurst.End, _ body: () -> Void) {
        pendingEnd = end
        body()
        pendingEnd = nil
        endBurst(end)
    }

    override func cut(_ sender: Any?) {
        guard selectedRange().length > 0 else { return }
        copy(sender)
        delete(sender)
        endBurst(.cut)
    }

    override func delete(_ sender: Any?) {
        guard !deleteWithFiller() else { return }
        super.delete(sender)
    }

    override func deleteBackward(_ sender: Any?) {
        guard !join(forward: false), !deleteWithFiller() else { return }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        guard !join(forward: true), !deleteWithFiller() else { return }
        if let storage = textStorage, selectedRange().length == 0, selectedRange().location >= storage.length - 1 { return }
        super.deleteForward(sender)
    }

    private func join(forward: Bool) -> Bool {
        guard selectedRange().length == 0, let storage = textStorage,
              TranscriptEditorBurst.joinRange(caret: selectedRange().location, forward: forward, in: storage.string as NSString) != nil
        else { return false }
        endBurst(.caretJump)
        let caret = selectedRange().location
        guard let range = TranscriptEditorBurst.joinRange(caret: caret, forward: forward, in: storage.string as NSString) else { return true }
        structural(.join) { replace(range, with: " ", caretAfter: !forward, joining: true) }
        return true
    }

    private func deleteWithFiller() -> Bool {
        let selection = selectedRange()
        guard selection.length > 0, let storage = textStorage,
              TranscriptEditorBurst.filler(deleting: selection, in: storage.string as NSString) == " " else { return false }
        structural(.join) { replace(selection, with: " ", caretAfter: true, joining: true) }
        return true
    }

    private func replace(_ range: NSRange, with string: String, caretAfter: Bool, joining: Bool = false) {
        guard let storage = textStorage, storage.length > 0, NSMaxRange(range) <= storage.length else { return }
        let source = joining
            ? min(NSMaxRange(range), storage.length - 1)
            : TranscriptEditorBurst.typingIndex(selection: NSRange(location: range.location, length: 0), in: storage.string as NSString) ?? 0
        let attributes = storage.attributes(at: source, effectiveRange: nil)
        guard shouldChangeText(in: range, replacementString: string) else { return }
        let length = (string as NSString).length
        storage.replaceCharacters(in: range, with: NSAttributedString(string: string, attributes: attributes))
        setSelectedRange(NSRange(location: range.location + (caretAfter ? length : 0), length: 0))
        didChangeText()
    }

    override func cancelOperation(_ sender: Any?) { done() }

    override func resignFirstResponder() -> Bool {
        endBurst(.resignedKey)
        return super.resignFirstResponder()
    }

    // With allowsUndo off the text view's own undoManager is nil, so the window's stack is asked directly.
    private var windowUndo: UndoManager? { window?.undoManager }

    @objc func undo(_ sender: Any?) {
        endBurst(.undo)
        windowUndo?.undo()
    }

    @objc func redo(_ sender: Any?) {
        endBurst(.undo)
        windowUndo?.redo()
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard let undoManager = windowUndo, item.action == #selector(undo(_:)) || item.action == #selector(redo(_:)) else {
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
        let selected = (storage.string as NSString).substring(with: selection)
        if let copying = handlers.copying {
            copying.copy(selected, pasteboard)
        } else {
            TranscriptPasteboard.write(selected, to: pasteboard)
        }
    }

    override func dragSelection(with event: NSEvent, offset mouseOffset: NSSize, slideBack: Bool) -> Bool {
        handlers.copying?.hides() != true && super.dragSelection(with: event, offset: mouseOffset, slideBack: slideBack)
    }

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        sendType != nil && handlers.copying?.hides() == true ? nil : super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    // MARK: - Clicks

    override func mouseMoved(with event: NSEvent) {
        guard headingHit(at: convert(event.locationInWindow, from: nil)) != nil else { return super.mouseMoved(with: event) }
        NSCursor.pointingHand.set()
    }

    override func cursorUpdate(with event: NSEvent) {
        guard headingHit(at: convert(event.locationInWindow, from: nil)) != nil else { return super.cursorUpdate(with: event) }
        NSCursor.pointingHand.set()
    }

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
            return .speaker(label: label, segmentID: segmentID(atCharacter: start), rect: rect)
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
        let groups = menuGroups(at: characterIndexForInsertion(at: point), keepsSelection: false)
        guard groups.contains(where: { !$0.isEmpty }) else { return nil }
        let menu = NSHostingMenu(rootView: MenuActionGroups(groups: groups).menuIcons())
        menu.allowsContextMenuPlugIns = false
        menu.automaticallyInsertsWritingToolsItems = true
        return menu
    }

    func menuGroups(at index: Int, keepsSelection: Bool) -> [[MenuActionItem]] {
        let selection = selectedRange()
        let inSelection = selection.length > 0 && (keepsSelection || NSLocationInRange(index, selection))
        if !inSelection, !keepsSelection { setSelectedRange(NSRange(location: index, length: 0)) }
        let at = inSelection ? selection.location : index
        let id = segmentID(atCharacter: at)
        let selected = selectedText
        let context = TranscriptTextMenuContext(
            selectedText: selected,
            link: id.flatMap { URL(string: "parola-seek://\($0)") },
            lookUp: selected == nil ? nil : { [weak self] in self?.lookUpSelection() }
        )
        var ids: Set<TranscriptSegment.ID> = id.map { [$0] } ?? []
        if inSelection, let storage = textStorage { ids = TranscriptEditorBurst.ids(in: storage, range: selection) }
        return handlers.menu(context, id, ids)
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

extension TranscriptEditorTextView: @MainActor NSAccessibilityCustomRotorItemSearchDelegate {
    func rotor(_ rotor: NSAccessibilityCustomRotor, resultFor search: NSAccessibilityCustomRotor.SearchParameters) -> NSAccessibilityCustomRotor.ItemResult? {
        let from = search.currentItem?.targetRange.location ?? selectedRange().location
        let hasCurrent = search.currentItem != nil
        guard let turn = Self.turn(in: turns(), from: from, hasCurrent: hasCurrent, forward: search.searchDirection == .next, filter: search.filterString)
        else { return nil }
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: self)
        result.targetRange = turn.range
        result.customLabel = turn.label
        return result
    }

    nonisolated static func turn(
        in turns: [TranscriptEditorTurn], from location: Int, hasCurrent: Bool, forward: Bool, filter: String
    ) -> TranscriptEditorTurn? {
        let matching = filter.isEmpty ? turns : turns.filter { $0.label.localizedCaseInsensitiveContains(filter) }
        if forward {
            return matching.first { hasCurrent ? $0.range.location > location : $0.range.location >= location }
        }
        return matching.last { $0.range.location < location }
    }
}
