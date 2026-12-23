import AppKit
import ParolaCore
import SwiftUI

/// What a right-click on transcript text knows when its menu is built.
struct TranscriptTextMenuContext {
    let selectedText: String?
    /// The seek link under the pointer, or at the start of the selection the click landed in.
    let link: URL?
    let lookUp: (() -> Void)?
}

/// What the text does with a right-click and with clicks that select nothing.
struct TranscriptTextHandlers {
    var menu: (TranscriptTextMenuContext) -> [[MenuActionItem]] = { _ in [] }
    /// A click that selected nothing, with the seek link under it.
    var onClick: ((URL?, NSEvent.ModifierFlags) -> Void)?
    var onDoubleClick: (() -> Void)?
    /// A double click goes to `onClick` in place of `onDoubleClick`, and a single click leaves the text to select.
    var seeksOnDoubleClick = false
    /// ⌘- and ⇧-clicks go to `onClick` instead of extending the text selection.
    var takesModifiedClicks = false
    /// Off where a container around the text already lists the same menu to VoiceOver, as a segment card does.
    var listsMenuAsActions = true
    /// How a selection is copied; as it is when nil.
    var copying: TranscriptCopying?
}

/// The spoken word's wash: the text view moves it as the clock moves, so a tick marks other characters and lays nothing out.
struct TranscriptKaraoke {
    let clock: TranscriptPlayback
    let wash: Color
    /// The characters to wash where the clock stands now, nil for none.
    let marked: @MainActor (TranscriptPlayback) -> NSRange?
}

/// A selection the text takes once, when it is next drawn, with the keys so Copy reaches it.
@MainActor
final class TranscriptTextSelection {
    let range: NSRange
    private var isTaken = false

    init(range: NSRange) {
        self.range = range
    }

    func take() -> NSRange? {
        guard !isTaken else { return nil }
        isTaken = true
        return range
    }
}

/// Read-only selectable transcript text whose right-click menu is ours, not the system's text menu.
struct TranscriptTextView: NSViewRepresentable {
    let text: AttributedString
    var color: Color = DS.Color.primaryText
    var leaf: String?
    var handlers = TranscriptTextHandlers()
    var karaoke: TranscriptKaraoke?
    var selection: TranscriptTextSelection?

    func makeNSView(context: Context) -> TranscriptNSTextView {
        TranscriptTextViewPool.take()
    }

    static func dismantleNSView(_ view: TranscriptNSTextView, coordinator: ()) {
        view.follow(nil)
        TranscriptTextViewPool.give(view)
    }

    func updateNSView(_ view: TranscriptNSTextView, context: Context) {
        let environment = context.environment
        view.handlers = handlers
        view.show(text, style: TranscriptTextStyle(environment: environment, color: color))
        if let range = selection?.take() { view.select(range) }
        view.follow(karaoke)
        let identifier = leaf.map { (environment.accessibilityIdentifierPath + [$0]).joined(separator: ".") }
        if view.accessibilityIdentifier() != identifier ?? "" { view.setAccessibilityIdentifier(identifier) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: TranscriptNSTextView, context: Context) -> CGSize? {
        view.show(text, style: TranscriptTextStyle(environment: context.environment, color: color))
        guard let width = proposal.width, width.isFinite else {
            let natural = view.naturalWidth()
            return CGSize(width: natural, height: view.height(forWidth: natural))
        }
        let fitted = max(width, 1)
        return CGSize(width: fitted, height: view.height(forWidth: fitted))
    }
}

/// The reading font and spacing the Text Size and serif settings pick, and the ink for runs that carry none.
struct TranscriptTextStyle: Hashable {
    let points: CGFloat
    let serif: Bool
    let leading: CGFloat
    let color: Color

    init(step: TranscriptTextStep, serif: Bool, color: Color) {
        points = step.points
        self.serif = serif
        leading = step.leading
        self.color = color
    }

    init(environment: EnvironmentValues, color: Color) {
        self.init(step: environment.transcriptTextStep, serif: environment.serifTranscript, color: color)
    }

    var font: NSFont {
        let base = NSFont.systemFont(ofSize: points)
        guard serif, let descriptor = base.fontDescriptor.withDesign(.serif) else { return base }
        return NSFont(descriptor: descriptor, size: points) ?? base
    }
}

extension NSAttributedString.Key {
    static let transcriptSeek = NSAttributedString.Key("ParolaTranscriptSeek")
}

@MainActor
enum TranscriptTextConversion {
    private static var colors: [Color: NSColor] = [:]
    private static var bases: [TranscriptTextStyle: [NSAttributedString.Key: Any]] = [:]

    static func nsColor(_ color: Color) -> NSColor {
        if let cached = colors[color] { return cached }
        let converted = NSColor(color)
        if colors.count > 256 { colors.removeAll() }
        colors[color] = converted
        return converted
    }

    static func baseAttributes(_ style: TranscriptTextStyle) -> [NSAttributedString.Key: Any] {
        if let cached = bases[style] { return cached }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = style.leading
        let base: [NSAttributedString.Key: Any] = [
            .font: style.font,
            .paragraphStyle: paragraph.copy(),
            .foregroundColor: nsColor(style.color),
        ]
        if bases.count > 64 { bases.removeAll() }
        bases[style] = base
        return base
    }

    /// The SwiftUI runs as AppKit attributes; a seek link becomes `.transcriptSeek`, so AppKit draws and follows no link.
    static func attributed(_ text: AttributedString, style: TranscriptTextStyle) -> NSAttributedString {
        let result = NSMutableAttributedString(string: String(text.characters), attributes: baseAttributes(style))
        for run in text.runs {
            let foreground = run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self]
            let background = run[AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self]
            let link = run[AttributeScopes.FoundationAttributes.LinkAttribute.self]
            guard foreground != nil || background != nil || link != nil else { continue }
            let range = NSRange(run.range, in: text)
            if let foreground { result.addAttribute(.foregroundColor, value: nsColor(foreground), range: range) }
            if let background { result.addAttribute(.backgroundColor, value: nsColor(background), range: range) }
            if let link {
                result.addAttribute(.transcriptSeek, value: link, range: range)
                result.addAttribute(.cursor, value: NSCursor.pointingHand, range: range)
            }
        }
        return result
    }
}

/// A lazy stack drops and builds rows all through a scroll; handing their text views on keeps AppKit's costly text view teardown out of it.
@MainActor
enum TranscriptTextViewPool {
    private static var spare: [TranscriptNSTextView] = []
    static let limit = 64

    static func take() -> TranscriptNSTextView {
        // SwiftUI may still be detaching a view it dismantled in this same update.
        guard let index = spare.lastIndex(where: { $0.superview == nil }) else { return TranscriptNSTextView.make() }
        return spare.remove(at: index)
    }

    static func give(_ view: TranscriptNSTextView) {
        guard spare.count < limit else { return }
        view.clear()
        spare.append(view)
    }
}

/// TextKit 1 fills a run's background over the line spacing below the line as well; the washes keep to the line itself.
final class TranscriptLayoutManager: NSLayoutManager {
    override func fillBackgroundRectArray(
        _ rectArray: UnsafePointer<NSRect>, count rectCount: Int, forCharacterRange charRange: NSRange, color: NSColor
    ) {
        guard let trimmed = trimmedRuns(UnsafeBufferPointer(start: rectArray, count: rectCount), at: charRange.location, color: color)
        else {
            super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
            return
        }
        trimmed.withUnsafeBufferPointer { rects in
            guard let base = rects.baseAddress else { return }
            super.fillBackgroundRectArray(base, count: rects.count, forCharacterRange: charRange, color: color)
        }
    }

    /// Nil for anything but a run's own background colour: the selection spans the spacing, as it does everywhere on the Mac.
    private func trimmedRuns(_ rects: UnsafeBufferPointer<NSRect>, at index: Int, color: NSColor) -> [NSRect]? {
        guard let storage = textStorage, index < storage.length,
              storage.attribute(.backgroundColor, at: index, effectiveRange: nil) as? NSColor == color
                || temporaryAttribute(.backgroundColor, atCharacterIndex: index, effectiveRange: nil) as? NSColor == color,
              let style = storage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle,
              style.lineSpacing > 0,
              let font = storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont
        else { return nil }
        let line = defaultLineHeight(for: font)
        return rects.map { rect in
            guard rect.height > line + style.lineSpacing / 2 else { return rect }
            return NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - style.lineSpacing)
        }
    }
}

final class TranscriptNSTextView: NSTextView {
    var handlers = TranscriptTextHandlers()

    private var shownText: AttributedString?
    private var shownStyle: TranscriptTextStyle?
    private var heights: [CGFloat: CGFloat] = [:]
    /// A second layout, made only for a width other than the one on screen, so SwiftUI's probing widths never re-wrap the text there.
    private var measuring: (layout: NSLayoutManager, container: NSTextContainer)?
    private var karaoke: TranscriptKaraoke?
    private var marked: (range: NSRange, wash: NSColor)?
    private var takesKeysInWindow = false

    static func make() -> TranscriptNSTextView {
        let storage = NSTextStorage()
        let layout = TranscriptLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        let view = TranscriptNSTextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.usesFindPanel = false
        view.usesFontPanel = false
        view.allowsUndo = false
        view.writingToolsBehavior = .none
        view.linkTextAttributes = [:]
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
        return view
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    /// Lays out only what changed; a selection survives a recolour or a new font, never new characters, which would shift it onto other words.
    func show(_ text: AttributedString, style: TranscriptTextStyle) {
        guard text != shownText || style != shownStyle, let storage = textStorage else { return }
        let attributed = TranscriptTextConversion.attributed(text, style: style)
        let sameCharacters = storage.string == attributed.string
        let sameLayout = sameCharacters && style.points == shownStyle?.points && style.serif == shownStyle?.serif
            && style.leading == shownStyle?.leading
        shownText = text
        shownStyle = style
        if sameLayout {
            storage.beginEditing()
            attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length)) { attributes, range, _ in
                storage.setAttributes(attributes, range: range)
            }
            storage.endEditing()
            return
        }
        let selection = selectedRange()
        heights.removeAll()
        unmark()
        storage.setAttributedString(attributed)
        guard selection.length > 0 else { return }
        setSelectedRange(sameCharacters ? selection : NSRange(location: min(selection.location, storage.length), length: 0))
    }

    /// Washes the characters the clock is on with a drawing-only attribute, and moves the wash each time the clock moves.
    func follow(_ karaoke: TranscriptKaraoke?) {
        if let clock = self.karaoke?.clock, clock !== karaoke?.clock { clock.unwatchClock(self) }
        self.karaoke = karaoke
        if let karaoke { karaoke.clock.watchClock(self) { [weak self] in self?.moveMark() } }
        moveMark()
    }

    private func moveMark() {
        guard let karaoke, let layoutManager, let storage = textStorage,
              let range = karaoke.marked(karaoke.clock), range.length > 0, NSMaxRange(range) <= storage.length
        else { return unmark() }
        let wash = TranscriptTextConversion.nsColor(karaoke.wash)
        if let marked, marked.range == range, marked.wash == wash { return }
        unmark()
        layoutManager.addTemporaryAttribute(.backgroundColor, value: wash, forCharacterRange: range)
        marked = (range, wash)
    }

    private func unmark() {
        guard let marked else { return }
        self.marked = nil
        guard let layoutManager, let storage = textStorage, NSMaxRange(marked.range) <= storage.length else { return }
        layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: marked.range)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        if let cached = heights[width] { return cached }
        let (layout, container) = layout(measuring: width)
        if container.size.width != width {
            container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
        layout.ensureLayout(for: container)
        let height = ceil(layout.usedRect(for: container).height)
        heights[width] = height
        return height
    }

    /// The view's own layout while it is off screen or already that wide, which drawing then reuses.
    private func layout(measuring width: CGFloat) -> (NSLayoutManager, NSTextContainer) {
        if let layoutManager, let textContainer, window == nil || textContainer.size.width == width {
            return (layoutManager, textContainer)
        }
        if let measuring { return measuring }
        let layout = NSLayoutManager()
        layout.backgroundLayoutEnabled = false
        let container = NSTextContainer(size: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        textStorage?.addLayoutManager(layout)
        measuring = (layout, container)
        return (layout, container)
    }

    /// A probe made off screen can leave the view's own container at the probed width, and only a frame change resets it.
    override func viewWillDraw() {
        if let textContainer, bounds.width > 0, textContainer.size.width != bounds.width {
            textContainer.size = NSSize(width: bounds.width, height: textContainer.size.height)
        }
        super.viewWillDraw()
    }

    func naturalWidth() -> CGFloat {
        guard let storage = textStorage else { return 0 }
        let unbounded = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let bounds = storage.boundingRect(with: unbounded, options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(bounds.width)
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func copy(_ sender: Any?) {
        copySelection(to: .general)
    }

    func copySelection(to pasteboard: NSPasteboard) {
        guard let selectedText else { return }
        if let copying = handlers.copying {
            copying.copy(selectedText, pasteboard)
        } else {
            TranscriptPasteboard.write(selectedText, to: pasteboard)
        }
    }

    override func dragSelection(with event: NSEvent, offset mouseOffset: NSSize, slideBack: Bool) -> Bool {
        handlers.copying?.hides() != true && super.dragSelection(with: event, offset: mouseOffset, slideBack: slideBack)
    }

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        sendType != nil && handlers.copying?.hides() == true ? nil : super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func clear() {
        follow(nil)
        handlers = TranscriptTextHandlers()
        takesKeysInWindow = false
        shownText = nil
        shownStyle = nil
        heights.removeAll()
        setSelectedRange(NSRange(location: 0, length: 0))
        textStorage?.setAttributedString(NSAttributedString())
        setAccessibilityIdentifier(nil)
    }

    var selectedText: String? {
        let selection = selectedRange()
        guard selection.length > 0, let storage = textStorage, NSMaxRange(selection) <= storage.length else { return nil }
        return (storage.string as NSString).substring(with: selection)
    }

    /// The segments the selection holds a letter of, in the order the text shows them.
    var selectedSegmentIDs: [TranscriptSegment.ID] {
        let selection = selectedRange()
        guard selection.length > 0, let storage = textStorage, NSMaxRange(selection) <= storage.length else { return [] }
        let string = storage.string as NSString
        var ids: [TranscriptSegment.ID] = []
        storage.enumerateAttribute(.transcriptSeek, in: selection) { value, range, _ in
            guard let id = ContinuousChunks.seekSegmentID(value as? URL), !ids.contains(id),
                  string.substring(with: range).contains(where: { !$0.isWhitespace }) else { return }
            ids.append(id)
        }
        return ids
    }

    /// Selects `range` and takes the keys, now or once the view is in a window.
    func select(_ range: NSRange) {
        guard let storage = textStorage, NSMaxRange(range) <= storage.length else { return }
        if let window {
            window.makeFirstResponder(self)
        } else {
            takesKeysInWindow = true
        }
        setSelectedRange(range)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard takesKeysInWindow, let window else { return }
        takesKeysInWindow = false
        let selection = selectedRange()
        window.makeFirstResponder(self)
        setSelectedRange(selection)
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, selectedRange().length > 0 { setSelectedRange(NSRange(location: selectedRange().location, length: 0)) }
        return resigned
    }

    override func mouseDown(with event: NSEvent) {
        let modified = !event.modifierFlags.intersection([.command, .shift]).isEmpty
        if handlers.takesModifiedClicks, modified, event.clickCount == 1 {
            takeMouseUp()
            handlers.onClick?(seekLink(at: characterIndex(for: event)), event.modifierFlags)
            return
        }
        super.mouseDown(with: event)
        guard selectedRange().length == 0 || event.clickCount > 1 else { return }
        switch (event.clickCount, handlers.seeksOnDoubleClick) {
        case (1, false), (2, true): handlers.onClick?(seekLink(at: characterIndex(for: event)), event.modifierFlags)
        case (2, false): handlers.onDoubleClick?()
        default: break
        }
    }

    /// Follows the click to its mouse-up, as NSTextView's own tracking does, so the tap gestures around the text never see it.
    private func takeMouseUp() {
        window?.trackEvents(
            matching: [.leftMouseUp, .leftMouseDragged], timeout: NSEvent.foreverDuration, mode: .eventTracking
        ) { next, stop in
            if next?.type != .leftMouseDragged { stop.pointee = true }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let index = characterIndex(for: event)
        let selection = selectedRange()
        let inSelection = selection.length > 0 && index.map { NSLocationInRange($0, selection) } == true
        if !inSelection, selection.length > 0 {
            setSelectedRange(NSRange(location: index ?? selection.location, length: 0))
        }
        let groups = handlers.menu(menuContext(clickedAt: inSelection ? selection.location : index))
        guard groups.contains(where: { !$0.isEmpty }) else { return nil }
        let menu = NSHostingMenu(rootView: MenuActionGroups(groups: groups).menuIcons())
        menu.allowsContextMenuPlugIns = false
        menu.automaticallyInsertsWritingToolsItems = false
        return menu
    }

    func menuContext(clickedAt index: Int?) -> TranscriptTextMenuContext {
        guard let selected = selectedText else {
            return TranscriptTextMenuContext(selectedText: nil, link: seekLink(at: index), lookUp: nil)
        }
        return TranscriptTextMenuContext(
            selectedText: selected,
            link: seekLink(at: index ?? selectedRange().location),
            lookUp: { [weak self] in self?.lookUpSelection() }
        )
    }

    private func lookUpSelection() {
        let selection = selectedRange()
        guard selection.length > 0 else { return }
        showDefinition(for: nil, range: selection, options: nil, baselineOriginProvider: nil)
    }

    private func characterIndex(for event: NSEvent) -> Int? {
        guard let layoutManager, let textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        var fraction: CGFloat = 0
        let index = layoutManager.characterIndex(
            for: point, in: textContainer, fractionOfDistanceBetweenInsertionPoints: &fraction
        )
        return min(index, storage.length - 1)
    }

    /// The link at `index`, or the nearest one after it, then before it: a click on a star or a blank line still names a segment.
    func seekLink(at index: Int?) -> URL? {
        guard let index, let storage = textStorage, storage.length > 0 else { return nil }
        let clamped = min(max(index, 0), storage.length - 1)
        var found: URL?
        let after = NSRange(location: clamped, length: storage.length - clamped)
        storage.enumerateAttribute(.transcriptSeek, in: after) { value, _, stop in
            if let url = value as? URL { found = url; stop.pointee = true }
        }
        if let found { return found }
        storage.enumerateAttribute(.transcriptSeek, in: NSRange(location: 0, length: clamped), options: .reverse) { value, _, stop in
            if let url = value as? URL { found = url; stop.pointee = true }
        }
        return found
    }

    /// VoiceOver lists the menu's enabled items as the text's actions, in the menu's order and words.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard handlers.listsMenuAsActions else { return nil }
        let groups = handlers.menu(menuContext(clickedAt: nil))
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
}
