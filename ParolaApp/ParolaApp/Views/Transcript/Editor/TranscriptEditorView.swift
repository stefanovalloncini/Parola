import AppKit
import ParolaCore
import SwiftUI

struct TranscriptEditorSource {
    struct Key: Equatable {
        let entryID: LibraryEntry.ID?
        let version: Int
        let options: TranscriptParagraphBuilder.Options
        let openings: [TranscriptSegment.ID: [Chapter.ID]]
    }

    let entryID: LibraryEntry.ID?
    let version: Int
    let segments: [TranscriptSegment]
    let options: TranscriptParagraphBuilder.Options
    let openings: [TranscriptSegment.ID: [Chapter.ID]]

    var key: Key { Key(entryID: entryID, version: version, options: options, openings: openings) }
}

struct TranscriptEditorDecorInputs: Equatable {
    var favorites: Set<TranscriptSegment.ID>
    var chapters: [Chapter]
    var timestamps: TranscriptTimestamps
    var speakerColorIndices: [String: Int]
    var look: TranscriptEditorDecor.Look
    var speakerColor: (String) -> NSColor

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.favorites == rhs.favorites && lhs.chapters == rhs.chapters && lhs.timestamps == rhs.timestamps
            && lhs.speakerColorIndices == rhs.speakerColorIndices && lhs.look == rhs.look
    }
}

@MainActor
final class TranscriptEditorController: NSObject {
    let scrollView: NSScrollView
    let textView: TranscriptEditorTextView

    private(set) var paragraphs: [TranscriptEditorParagraph] = []
    private var starts: [Int] = [0]
    private(set) var segmentRanges: [TranscriptSegment.ID: NSRange] = [:]
    private(set) var layoutOptions = TranscriptParagraphBuilder.Options(showsSpeakers: false)
    private var builtKey: TranscriptEditorSource.Key?
    private var pendingKey: TranscriptEditorSource.Key?
    private var buildTask: Task<Void, Never>?
    private var style: TranscriptEditorStyle?
    private var decor: TranscriptEditorDecorInputs?
    private var highlighted: NSRange?
    private var currentSegmentID: TranscriptSegment.ID?
    private var burst = TranscriptEditorBurst()
    private var patching = false
    private var endAfterChange: TranscriptEditorBurst.End?
    private var idleTask: Task<Void, Never>?
    private var expecting: [TranscriptSegment]?
    private var deferredCommit = false
    private var hint: NSTextField?
    private var hintTask: Task<Void, Never>?
    private var lastUpdate: (source: TranscriptEditorSource, style: TranscriptEditorStyle, decor: TranscriptEditorDecorInputs)?
    var detach: () -> Void = {}
    var commit: (TranscriptEditorCommit) -> TranscriptTextReconcile.Outcome? = { _ in nil }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    static let synchronousBuildCap = 200

    override init() {
        textView = TranscriptEditorTextView.make()
        scrollView = NSScrollView()
        super.init()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = textView
        textView.textLayoutManager?.delegate = self
        textView.delegate = self
        textView.textStorage?.delegate = self
        textView.endBurst = { [weak self] reason in self?.endBurst(reason) }
        textView.burstIsOpen = { [weak self] in self?.burst.isOpen ?? false }
        NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey(_:)), name: NSWindow.didResignKeyNotification, object: nil)
    }

    @objc private func windowResignedKey(_ note: Notification) {
        guard let window = note.object as? NSWindow, window === textView.window else { return }
        endBurst(.resignedKey)
    }

    var storage: NSTextStorage? { textView.textStorage }

    func update(source: TranscriptEditorSource, style: TranscriptEditorStyle, decor: TranscriptEditorDecorInputs, current: TranscriptSegment.ID?) {
        lastUpdate = (source, style, decor)
        let styleChanged = style != self.style
        let decorChanged = decor != self.decor
        self.style = style
        self.decor = decor
        currentSegmentID = current
        let key = source.key
        if key != builtKey, key != pendingKey {
            if let expecting, let builtKey, key.entryID == builtKey.entryID, key.options == builtKey.options,
               key.openings == builtKey.openings, source.segments == expecting {
                self.builtKey = key
                self.expecting = nil
            } else if burst.isOpen, key.entryID == builtKey?.entryID {
                commitThenUpdate()
            } else {
                burst = TranscriptEditorBurst()
                expecting = nil
                rebuild(source, style: style)
            }
        } else if styleChanged, builtKey != nil {
            restyle()
        } else if decorChanged, builtKey != nil {
            redrawDecor()
        }
        highlight(current)
    }

    private func rebuild(_ source: TranscriptEditorSource, style: TranscriptEditorStyle) {
        buildTask?.cancel()
        let key = source.key
        pendingKey = key
        let fresh = builtKey?.entryID != key.entryID || paragraphs.isEmpty
        if source.segments.count <= Self.synchronousBuildCap {
            let built = Self.build(source, style: style, attributed: fresh)
            land(built, key: key, fresh: fresh, builtWith: style)
            return
        }
        buildTask = Task { [weak self] in
            let built = await Task.detached(priority: .userInitiated) { Self.build(source, style: style, attributed: fresh) }.value
            guard !Task.isCancelled else { return }
            self?.land(built, key: key, fresh: fresh, builtWith: style)
        }
    }

    private struct Built: @unchecked Sendable {
        // The attributed string is made once and never mutated after.
        let paragraphs: [TranscriptEditorParagraph]
        let text: NSAttributedString?
    }

    nonisolated private static func build(_ source: TranscriptEditorSource, style: TranscriptEditorStyle, attributed: Bool) -> Built {
        let paragraphs = TranscriptEditorDocument.paragraphs(
            segments: source.segments, options: source.options, chapterOpenings: source.openings
        )
        return Built(paragraphs: paragraphs, text: attributed ? TranscriptEditorDocument.attributed(paragraphs, style: style) : nil)
    }

    private func land(_ built: Built, key: TranscriptEditorSource.Key, fresh: Bool, builtWith builtStyle: TranscriptEditorStyle) {
        guard let storage, let style else { return }
        pendingKey = nil
        builtKey = key
        layoutOptions = key.options
        clearHighlight()
        if fresh, let text = built.text {
            paragraphs = built.paragraphs
            withPatching {
                storage.setAttributedString(text)
                textView.setSelectedRange(NSRange(location: 0, length: 0))
            }
            scrollView.contentView.scroll(to: .zero)
            reindex()
            if builtStyle != style { restyle() }
        } else {
            patch(to: built.paragraphs, style: style)
        }
        highlight(currentSegmentID)
    }

    private func patch(to next: [TranscriptEditorParagraph], style: TranscriptEditorStyle) {
        guard let storage else { return }
        let hunks = TranscriptEditorPatch.hunks(from: paragraphs, to: next)
        guard !hunks.isEmpty else {
            paragraphs = next
            return
        }
        let newStarts = TranscriptEditorDocument.paragraphStarts(next)
        let origin = scrollView.contentView.bounds.origin
        withPatching {
            storage.beginEditing()
            for replacement in TranscriptEditorPatch.replacements(hunks, oldStarts: starts).reversed() {
                storage.replaceCharacters(
                    in: replacement.range, with: TranscriptEditorDocument.attributed(next[replacement.paragraphs], style: style)
                )
            }
            storage.endEditing()
            paragraphs = next
            reindex()
            let caret = hunks.first.map { newStarts[$0.new.lowerBound] } ?? 0
            textView.setSelectedRange(NSRange(location: min(caret, max(storage.length - 1, 0)), length: 0))
        }
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func withPatching(_ body: () -> Void) {
        let was = patching
        patching = true
        body()
        patching = was
    }

    private func restyle() {
        guard let storage, let style else { return }
        let fresh = TranscriptEditorDocument.attributed(paragraphs, style: style)
        guard fresh.string == storage.string else { return }
        withPatching {
            storage.beginEditing()
            fresh.enumerateAttributes(in: NSRange(location: 0, length: fresh.length)) { attributes, range, _ in
                storage.setAttributes(attributes, range: range)
            }
            storage.endEditing()
        }
        placeTop()
        redrawDecor()
    }

    private func reindex() {
        starts = TranscriptEditorDocument.paragraphStarts(paragraphs)
        segmentRanges = TranscriptEditorDocument.segmentRanges(paragraphs)
        placeTop()
    }

    // TextKit keeps no gap above the first paragraph, so its heading is drawn in the inset.
    private func placeTop() {
        guard let style else { return }
        textView.topInset = DS.Spacing.large + (paragraphs.first.map(style.spacingBefore) ?? 0)
    }

    private func redrawDecor() {
        guard let layout = textView.textLayoutManager else { return }
        layout.invalidateLayout(for: layout.documentRange)
        layout.textViewportLayoutController.layoutViewport()
        textView.needsDisplay = true
    }

    // MARK: - Editing

    private func commitThenUpdate() {
        guard !deferredCommit else { return }
        deferredCommit = true
        Task { [weak self] in
            guard let self else { return }
            deferredCommit = false
            endBurst(.leftEditing)
            guard expecting == nil, let last = lastUpdate else { return }
            update(source: last.source, style: last.style, decor: last.decor, current: currentSegmentID)
        }
    }

    func endBurst(_ reason: TranscriptEditorBurst.End) {
        idleTask?.cancel()
        idleTask = nil
        guard burst.isOpen, !patching, let storage else { return }
        if textView.hasMarkedText() {
            guard reason != .idle else { return scheduleIdle() }
            textView.unmarkText()
        }
        guard let taken = burst.take() else { return }
        let starts = Self.paragraphStarts(of: storage.string as NSString)
        guard starts.count == paragraphs.count + 1 else { return resetToMirror() }
        let low = Self.paragraph(containing: taken.range.location, starts: starts)
        let high = Self.paragraph(containing: max(NSMaxRange(taken.range) - 1, taken.range.location), starts: starts)
        let outcome = commit(TranscriptEditorCommit(
            entryID: builtKey?.entryID, runs: runs(paragraphs: low...high, starts: starts, touched: taken.ids),
            layout: layoutOptions, typed: taken.typed
        ))
        let next = outcome.map {
            TranscriptEditorDocument.paragraphs(segments: $0.segments, options: layoutOptions, chapterOpenings: builtKey?.openings ?? [:])
        } ?? paragraphs
        expecting = outcome?.segments
        settle(to: next, dirty: low...high, storageStarts: starts)
        for notice in outcome?.notices ?? [] {
            if case .merged(let ids) = notice, let survivor = ids.first { showMergedHint(at: survivor) }
        }
    }

    private func runs(paragraphs dirty: ClosedRange<Int>, starts: [Int], touched: Set<TranscriptSegment.ID>) -> [TranscriptTextRun] {
        guard let storage else { return [] }
        var runs: [TranscriptTextRun] = []
        for index in dirty {
            let range = NSRange(location: starts[index], length: starts[index + 1] - starts[index])
            let read = TranscriptEditorDocument.runs(of: storage, in: range).map {
                TranscriptTextRun(segmentID: $0.segmentID, text: $0.text, paragraph: index, speaker: $0.speaker)
            }
            let pieces = paragraphs[index].pieces.map(\.id)
            let present = Set(read.map(\.segmentID))
            let emptied = pieces.filter { touched.contains($0) && !present.contains($0) }.map {
                TranscriptTextRun(segmentID: $0, text: "", paragraph: index, speaker: paragraphs[index].speaker)
            }
            let order = Dictionary(pieces.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            runs += (read + emptied).enumerated()
                .sorted { (order[$0.element.segmentID] ?? .max, $0.offset) < (order[$1.element.segmentID] ?? .max, $1.offset) }
                .map(\.element)
        }
        return runs
    }

    private struct Marked: Hashable {
        let paragraph: TranscriptEditorParagraph
        let dirty: Bool
    }

    private func settle(to next: [TranscriptEditorParagraph], dirty: ClosedRange<Int>, storageStarts: [Int]) {
        guard let storage, let style else { return }
        let old = paragraphs.enumerated().map { Marked(paragraph: $1, dirty: dirty.contains($0)) }
        let hunks = TranscriptEditorPatch.hunks(from: old, to: next.map { Marked(paragraph: $0, dirty: false) })
        let selection = textView.selectedRange()
        var caret = selection.location
        var replaced = false
        withPatching {
            storage.beginEditing()
            for hunk in hunks.reversed() {
                let range = NSRange(
                    location: storageStarts[hunk.old.lowerBound],
                    length: storageStarts[hunk.old.upperBound] - storageStarts[hunk.old.lowerBound]
                )
                let text = TranscriptEditorDocument.attributed(next[hunk.new], style: style)
                if (storage.string as NSString).substring(with: range) == text.string {
                    text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, run, _ in
                        storage.setAttributes(attributes, range: NSRange(location: range.location + run.location, length: run.length))
                    }
                    continue
                }
                storage.replaceCharacters(in: range, with: text)
                replaced = true
                if caret >= NSMaxRange(range) {
                    caret += text.length - range.length
                } else if caret >= range.location {
                    caret = range.location + min(caret - range.location, max(text.length - 1, 0))
                }
            }
            storage.endEditing()
            paragraphs = next
            reindex()
            if replaced { textView.setSelectedRange(NSRange(location: min(caret, max(storage.length - 1, 0)), length: 0)) }
        }
        updateTypingAttributes()
    }

    private func resetToMirror() {
        guard let storage, let style else { return }
        let selection = textView.selectedRange()
        withPatching {
            storage.setAttributedString(TranscriptEditorDocument.attributed(paragraphs, style: style))
            reindex()
            textView.setSelectedRange(NSRange(location: min(selection.location, max(storage.length - 1, 0)), length: 0))
        }
    }

    nonisolated static func paragraphStarts(of string: NSString) -> [Int] {
        var starts = [0]
        var location = 0
        while location < string.length {
            let newline = string.range(of: "\n", options: .literal, range: NSRange(location: location, length: string.length - location))
            guard newline.location != NSNotFound else { break }
            location = NSMaxRange(newline)
            starts.append(location)
        }
        if starts.last != string.length { starts.append(string.length) }
        return starts
    }

    nonisolated static func paragraph(containing location: Int, starts: [Int]) -> Int {
        var low = 0
        var high = starts.count - 2
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= location { low = mid } else { high = mid - 1 }
        }
        return max(low, 0)
    }

    private func scheduleIdle() {
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(TranscriptEditorBurst.quiet))
            guard !Task.isCancelled, let self, burst.isDue(at: now()) else { return }
            endBurst(.idle)
        }
    }

    private func updateTypingAttributes() {
        guard let storage,
              let index = TranscriptEditorBurst.typingIndex(selection: textView.selectedRange(), in: storage.string as NSString)
        else { return }
        textView.typingAttributes = storage.attributes(at: index, effectiveRange: nil)
    }

    private func showMergedHint(at id: TranscriptSegment.ID) {
        guard let range = segmentRanges[id].map(trimmedLead), let layout = textView.textLayoutManager,
              let location = textRange(NSRange(location: range.location, length: 0))?.location else { return }
        var line: CGRect?
        layout.enumerateTextSegments(in: NSTextRange(location: location), type: .standard, options: []) { _, frame, _, _ in
            line = frame
            return false
        }
        guard let line else { return }
        let label = hint ?? NSTextField(labelWithString: "")
        hint = label
        label.stringValue = String(localized: "Merged")
        label.font = style.map { .systemFont(ofSize: $0.timeFont.pointSize) } ?? .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = decor?.look.secondary ?? .secondaryLabelColor
        label.sizeToFit()
        let origin = textView.textContainerOrigin
        label.setFrameOrigin(CGPoint(
            x: max(2, origin.x - TranscriptEditorDecor.starGutter - label.frame.width),
            y: origin.y + line.minY + (line.height - label.frame.height) / 2
        ))
        if label.superview !== textView { textView.addSubview(label) }
        NSAccessibility.post(element: textView, notification: .announcementRequested, userInfo: [.announcement: label.stringValue])
        hintTask?.cancel()
        hintTask = Task { [weak label] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            label?.removeFromSuperview()
        }
    }

    // MARK: - Karaoke

    private func highlight(_ id: TranscriptSegment.ID?) {
        let next = id.flatMap { segmentRanges[$0] }.map(trimmedLead)
        guard next != highlighted else { return }
        clearHighlight()
        guard let next, let range = textRange(next), let color = decor?.look.highlight else { return }
        textView.textLayoutManager?.addRenderingAttribute(.foregroundColor, value: color, for: range)
        highlighted = next
    }

    private func clearHighlight() {
        guard let highlighted else { return }
        self.highlighted = nil
        guard let range = textRange(highlighted) else { return }
        textView.textLayoutManager?.removeRenderingAttribute(.foregroundColor, for: range)
    }

    private func trimmedLead(_ range: NSRange) -> NSRange {
        guard range.location > 0, let storage, range.length > 0,
              (storage.string as NSString).character(at: range.location) == 0x20 else { return range }
        return NSRange(location: range.location + 1, length: range.length - 1)
    }

    func textRange(_ range: NSRange) -> NSTextRange? {
        guard let layout = textView.textLayoutManager, let storage, NSMaxRange(range) <= storage.length,
              let start = layout.location(layout.documentRange.location, offsetBy: range.location),
              let end = layout.location(start, offsetBy: range.length) else { return nil }
        return NSTextRange(location: start, end: end)
    }

    // MARK: - Reading back

    func runs(touching range: NSRange) -> [TranscriptTextRun] {
        guard let storage, storage.length > 0 else { return [] }
        let string = storage.string as NSString
        let clamped = NSRange(location: min(range.location, storage.length), length: 0)
        let whole = string.paragraphRange(for: NSUnionRange(clamped, NSRange(location: min(NSMaxRange(range), storage.length), length: 0)))
        return TranscriptEditorDocument.runs(of: storage, in: whole)
    }

    func turnText(containing id: TranscriptSegment.ID) -> String {
        guard let paragraph = paragraphs.first(where: { $0.pieces.contains { $0.id == id } }) else { return "" }
        let body = paragraph.pieces.map(\.text).joined(separator: " ")
        return paragraph.heading?.label.map { $0 + "\n" + body } ?? body
    }

    func hostRect(_ rect: CGRect) -> CGRect {
        let converted = textView.convert(rect, to: scrollView)
        guard !scrollView.isFlipped else { return converted }
        return CGRect(x: converted.minX, y: scrollView.bounds.height - converted.maxY, width: converted.width, height: converted.height)
    }

    // MARK: - Headings

    fileprivate func decor(for element: NSTextElement) -> TranscriptEditorDecor? {
        guard let decor, let paragraph = element as? NSTextParagraph else { return nil }
        let text = paragraph.attributedString
        guard text.length > 0 else { return nil }
        let mark = text.attribute(.parolaHeading, at: 0, effectiveRange: nil) as? TranscriptEditorHeadingMark
        var stars: [Int] = []
        if !decor.favorites.isEmpty {
            var seen = Set<TranscriptSegment.ID>()
            let string = text.string as NSString
            text.enumerateAttribute(.parolaSegment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                guard let id = value as? TranscriptSegment.ID, decor.favorites.contains(id), seen.insert(id).inserted else { return }
                var offset = range.location
                while offset < NSMaxRange(range), string.character(at: offset) == 0x20 { offset += 1 }
                if offset < NSMaxRange(range) { stars.append(offset) }
            }
        }
        guard mark != nil || !stars.isEmpty else { return nil }
        var drawn = TranscriptEditorDecor(look: decor.look)
        drawn.starOffsets = stars
        guard let mark else { return drawn }
        let start = text.attribute(.parolaTurnStart, at: 0, effectiveRange: nil) as? Double ?? 0
        drawn.showsLine = mark.showsLine
        drawn.label = mark.label
        if let speaker = text.attribute(.parolaSpeaker, at: 0, effectiveRange: nil) as? String {
            drawn.labelColor = decor.speakerColor(speaker)
        } else {
            drawn.labelColor = decor.look.primary
        }
        drawn.time = mark.showsLine ? decor.timestamps.text(start) : nil
        drawn.chapters = mark.chapterIDs.compactMap { id in
            decor.chapters.first { $0.id == id }.map {
                TranscriptEditorDecor.ChapterLine(id: id, title: $0.title, time: decor.timestamps.text($0.start))
            }
        }
        return drawn
    }
}

struct TranscriptEditorCommit {
    let entryID: LibraryEntry.ID?
    let runs: [TranscriptTextRun]
    let layout: TranscriptParagraphBuilder.Options
    let typed: Bool
}

extension TranscriptEditorController: NSTextViewDelegate {
    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
        guard !patching else { return true }
        guard let replacementString, let storage else { return true }
        let string = storage.string as NSString
        guard NSMaxRange(range) <= string.length,
              replacementString.rangeOfCharacter(from: .newlines) == nil,
              string.rangeOfCharacter(from: .newlines, options: [], range: range).location == NSNotFound else { return false }
        burst.touched(TranscriptEditorBurst.ids(in: storage, range: range))
        if TranscriptEditorBurst.deletionCrossesBoundary(range, in: storage) { endAfterChange = .crossedBoundary }
        return true
    }

    func textDidChange(_ notification: Notification) {
        guard !patching else { return }
        if let end = endAfterChange {
            endAfterChange = nil
            endBurst(end)
        } else if burst.isOpen {
            scheduleIdle()
        }
    }

    func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRange old: NSRange, toCharacterRange new: NSRange) -> NSRange {
        guard let length = storage?.length, length > 0, new.length == 0, new.location >= length else { return new }
        return NSRange(location: length - 1, length: 0)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !patching else { return }
        if burst.endsOnSelection(textView.selectedRange()), endAfterChange == nil { endBurst(.caretJump) }
        updateTypingAttributes()
    }
}

extension TranscriptEditorController: NSTextStorageDelegate {
    nonisolated func textStorage(
        _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        nonisolated(unsafe) let storage = textStorage
        MainActor.assumeIsolated {
            guard !patching else { return }
            burst.edited(editedRange, delta: delta, ids: TranscriptEditorBurst.ids(in: storage, range: editedRange), at: now())
        }
    }
}

extension TranscriptEditorController: NSTextLayoutManagerDelegate {
    nonisolated func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation, in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        let fragment = TranscriptEditorFragment(textElement: textElement, range: textElement.elementRange)
        nonisolated(unsafe) let element = textElement
        fragment.decor = MainActor.assumeIsolated { decor(for: element) }
        return fragment
    }
}

struct TranscriptEditorActions {
    var heading: (TranscriptEditorHeadingHit) -> Void
    var seek: (TranscriptSegment.ID) -> Void
    var menu: (TranscriptTextMenuContext, TranscriptSegment.ID?, String) -> [[MenuActionItem]]
    var commit: (TranscriptEditorCommit) -> TranscriptTextReconcile.Outcome? = { _ in nil }
    var attach: (TranscriptEditorController) -> Void = { _ in }
}

struct TranscriptEditorView: NSViewRepresentable {
    let source: TranscriptEditorSource
    let style: TranscriptEditorStyle
    let decor: TranscriptEditorDecorInputs
    let currentSegmentID: TranscriptSegment.ID?
    let columnWidth: CGFloat
    let handlers: TranscriptEditorActions
    var leaf = "Editor.Text"

    func makeCoordinator() -> TranscriptEditorController {
        TranscriptEditorController()
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.scrollView
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        let controller = context.coordinator
        let handlers = handlers
        controller.textView.handlers = TranscriptEditorHandlers(
            heading: { [weak controller] hit in
                guard let controller else { return }
                if case .speaker(let label, let rect) = hit {
                    handlers.heading(.speaker(label: label, rect: controller.hostRect(rect)))
                } else {
                    handlers.heading(hit)
                }
            },
            seek: handlers.seek,
            menu: { [weak controller] context, id in
                handlers.menu(context, id, id.flatMap { controller?.turnText(containing: $0) } ?? "")
            }
        )
        controller.commit = handlers.commit
        handlers.attach(controller)
        controller.textView.columnWidth = columnWidth
        controller.update(source: source, style: style, decor: decor, current: currentSegmentID)
        let identifier = (context.environment.accessibilityIdentifierPath + [leaf]).joined(separator: ".")
        if controller.textView.accessibilityIdentifier() != identifier { controller.textView.setAccessibilityIdentifier(identifier) }
    }

    static func dismantleNSView(_ view: NSScrollView, coordinator: TranscriptEditorController) {
        coordinator.endBurst(.leftEditing)
        coordinator.detach()
    }
}

struct TranscriptEditorPane: View {
    let host: TranscriptHost

    @Environment(AppModel.self) private var model
    @Environment(\.transcriptTextStep) private var textStep
    @Environment(\.serifTranscript) private var serif
    @State private var assigning: Assigning?
    @State private var renamingSpeaker: String?
    @State private var draftSpeakerName = ""

    private struct Assigning: Equatable {
        let label: String
        let rect: CGRect
    }

    var body: some View {
        let segments = host.transcript?.segments ?? []
        let openings = ChapterPlacement.openings(chapters: host.chapters, segments: segments)
        let options = TranscriptParagraphBuilder.Options(
            showsSpeakers: host.speakers.count >= 2, chapterOpenings: Set(openings.keys)
        )
        TranscriptEditorView(
            source: TranscriptEditorSource(
                entryID: host.entryID, version: host.version, segments: segments, options: options, openings: openings
            ),
            style: style,
            decor: decorInputs,
            currentSegmentID: host.playback.currentSegmentID,
            columnWidth: textStep.measure,
            handlers: handlers(segments: segments)
        )
        .overlay(alignment: .topLeading) { assignAnchor }
        .alert("Rename speaker", isPresented: isRenamingSpeaker, presenting: renamingSpeaker) { current in
            TextField("Name", text: $draftSpeakerName)
            Button("Cancel", role: .cancel) { renamingSpeaker = nil }
            Button("Rename") {
                let trimmed = draftSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines)
                renamingSpeaker = nil
                model.renameSpeakerLabel(current, to: trimmed)
            }
        }
    }

    private var style: TranscriptEditorStyle {
        let text = TranscriptTextStyle(step: textStep, serif: serif, color: DS.Color.primaryText)
        let timeSize = textStep.scaled(12)
        return TranscriptEditorStyle(
            font: text.font,
            leading: text.leading,
            textColor: TranscriptTextConversion.nsColor(DS.Color.primaryText),
            labelFont: .systemFont(ofSize: textStep.scaled(13), weight: .medium),
            chapterFont: .systemFont(ofSize: textStep.scaled(20), weight: .semibold),
            timeFont: model.monospacedTimestamps ? .monospacedSystemFont(ofSize: timeSize, weight: .regular) : .systemFont(ofSize: timeSize),
            timestampsShown: model.transcriptTimestamps.shown
        )
    }

    private var decorInputs: TranscriptEditorDecorInputs {
        let _ = model.themeRevision
        let host = host
        return TranscriptEditorDecorInputs(
            favorites: host.favorites,
            chapters: host.chapters,
            timestamps: model.transcriptTimestamps,
            speakerColorIndices: host.speakerColorIndices,
            look: TranscriptEditorDecor.Look(
                style: style,
                primary: TranscriptTextConversion.nsColor(DS.Color.primaryText),
                secondary: TranscriptTextConversion.nsColor(DS.Color.secondaryText),
                star: TranscriptTextConversion.nsColor(DS.Color.accentInk),
                highlight: TranscriptTextConversion.nsColor(DS.Color.highlightInk)
            ),
            speakerColor: { TranscriptTextConversion.nsColor(host.speakerColor(for: $0)) }
        )
    }

    private func handlers(segments: [TranscriptSegment]) -> TranscriptEditorActions {
        let host = host
        let model = model
        return TranscriptEditorActions(
            heading: { hit in
                switch hit {
                case .speaker(let label, let rect):
                    guard host.isEditable else { return }
                    assigning = Assigning(label: label, rect: rect)
                case .turnTime(let id):
                    host.playback.chooseSegment(id: id)
                case .chapterTime(let id):
                    guard let chapter = host.chapters.first(where: { $0.id == id }) else { return }
                    host.playback.seekAndPlay(seconds: chapter.start)
                }
            },
            seek: { id in host.playback.chooseSegment(id: id) },
            menu: { context, id, turnText in
                ParagraphMenu(
                    segment: id.flatMap { id in host.transcript?.segments.first { $0.id == id } },
                    context: context,
                    turnText: turnText,
                    isOneVoice: host.speakers.count < 2,
                    host: host,
                    model: model
                ).groups
            },
            commit: { change in
                model.commitTranscriptText(entryID: change.entryID, runs: change.runs, layout: change.layout, typed: change.typed)
            },
            attach: { controller in
                let owner = ObjectIdentifier(controller)
                guard model.transcriptTextFlush?.owner != owner else { return }
                model.transcriptTextFlush = TranscriptTextFlush(owner: owner) { [weak controller] in controller?.endBurst(.leftEditing) }
                controller.detach = {
                    if model.transcriptTextFlush?.owner == owner { model.transcriptTextFlush = nil }
                }
            }
        )
    }

    @ViewBuilder
    private var assignAnchor: some View {
        if let assigning {
            Color.clear
                .frame(width: max(assigning.rect.width, 1), height: max(assigning.rect.height, 1))
                .offset(x: assigning.rect.minX, y: assigning.rect.minY)
                .popover(isPresented: isAssigning, arrowEdge: .bottom) {
                    AssignSpeakerPopover(label: assigning.label) {
                        draftSpeakerName = assigning.label
                        renamingSpeaker = assigning.label
                    }
                    .environment(model)
                }
                .allowsHitTesting(false)
        }
    }

    private var isAssigning: Binding<Bool> {
        Binding(get: { assigning != nil }, set: { if !$0 { assigning = nil } })
    }

    private var isRenamingSpeaker: Binding<Bool> {
        Binding(get: { renamingSpeaker != nil }, set: { if !$0 { renamingSpeaker = nil } })
    }
}
