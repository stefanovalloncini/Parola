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

    private var layout = TranscriptEditorLayout()
    var paragraphs: [TranscriptEditorParagraph] { layout.paragraphs }
    private var segmentList: [TranscriptSegment] = []
    private var starts: [Int] = [0]
    private var pieceParagraph: [TranscriptSegment.ID: Int] = [:]
    private var estimatedCache: [TranscriptSegment.ID: [NSRange]] = [:]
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
    private var typingSince: TimeInterval?
    private var clickMonitor: Any?
    private var landing: Task<Void, Never>?
    private var deferredCommit = false
    private var restylePending = false
    private var hint: NSTextField?
    private var hintTask: Task<Void, Never>?
    private var lastUpdate: (source: TranscriptEditorSource, style: TranscriptEditorStyle, decor: TranscriptEditorDecorInputs)?
    private var segmentsByID: [TranscriptSegment.ID: TranscriptSegment] = [:]
    private(set) var find = TranscriptEditorFindInputs()
    private var paintedCurrent: NSRange?
    private var follows = false
    private var lastTurnStart: Double?
    var detach: () -> Void = {}
    var commit: (TranscriptEditorCommit) -> TranscriptTextReconcile.Outcome? = { _ in nil }
    var userScrolled: () -> Void = {}
    var takePlace: () -> TranscriptEditorPlace? = { nil }
    var leave: (TranscriptSegment.ID?) -> Void = { _ in }
    var announce: ((String) -> Void)?
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    static let synchronousBuildCap = 200

    init(defaults: UserDefaults = .standard) {
        textView = TranscriptEditorTextView.make(defaults: defaults)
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
        textView.estimatedRanges = { [weak self] range in
            guard let self, let storage else { return [] }
            return estimatedRanges(in: storage, range: range)
        }
        textView.turns = { [weak self] in self?.turns() ?? [] }
        NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey(_:)), name: NSWindow.didResignKeyNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(liveScrollStarted(_:)), name: NSScrollView.willStartLiveScrollNotification, object: scrollView
        )
        NotificationCenter.default.addObserver(self, selector: #selector(menuWillAct(_:)), name: NSMenu.willSendActionNotification, object: nil)
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.endBurst(.caretJump)
            return event
        }
    }

    func tearDown() {
        landing?.cancel()
        clickMonitor.map(NSEvent.removeMonitor)
        clickMonitor = nil
        detach()
    }

    // A button or a menu item works on the transcript in the model, so what was typed gets there first.
    @objc private func menuWillAct(_ note: Notification) {
        endBurst(.caretJump)
    }

    @objc private func windowResignedKey(_ note: Notification) {
        guard let window = note.object as? NSWindow, window === textView.window else { return }
        endBurst(.resignedKey)
    }

    @objc private func liveScrollStarted(_ note: Notification) {
        userScrolled()
    }

    var storage: NSTextStorage? { textView.textStorage }

    func update(
        source: TranscriptEditorSource, style: TranscriptEditorStyle, decor: TranscriptEditorDecorInputs, current: TranscriptSegment.ID?,
        find: TranscriptEditorFindInputs = .init(), follows: Bool = false
    ) {
        lastUpdate = (source, style, decor)
        let styleChanged = style != self.style
        let decorChanged = decor != self.decor
        self.style = style
        self.decor = decor
        self.follows = follows
        currentSegmentID = current
        let key = source.key
        var handled = false
        if key != builtKey, key != pendingKey {
            if pendingKey == nil, let builtKey, key.entryID == builtKey.entryID, key.options == builtKey.options,
               key.openings == builtKey.openings, source.segments == segmentList {
                self.builtKey = key
            } else if burst.isOpen, key.entryID == builtKey?.entryID {
                if styleChanged { restylePending = true }
                commitThenUpdate()
                handled = true
            } else {
                burst = TranscriptEditorBurst()
                rebuild(source, style: style)
                handled = true
            }
        }
        if !handled, styleChanged || restylePending, builtKey != nil, pendingKey == nil {
            if burst.isOpen {
                restylePending = true
                commitThenUpdate()
            } else {
                restyle()
            }
        } else if !handled, decorChanged, builtKey != nil {
            redrawDecor()
        }
        highlight(current)
        if find != self.find {
            let old = self.find
            self.find = find
            if old.matches == find.matches {
                repaintCurrent(from: old.currentID)
            } else {
                paintFind()
            }
            if find.currentID != nil, find.currentID != old.currentID { scrollToCurrentMatch() }
        }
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
        let layout: TranscriptEditorLayout
        let list: [TranscriptSegment]
        let segments: [TranscriptSegment.ID: TranscriptSegment]
        let text: NSAttributedString?
    }

    nonisolated private static func build(_ source: TranscriptEditorSource, style: TranscriptEditorStyle, attributed: Bool) -> Built {
        let layout = TranscriptEditorDocument.layout(segments: source.segments, options: source.options, chapterOpenings: source.openings)
        return Built(
            layout: layout, list: source.segments, segments: index(source.segments),
            text: attributed ? TranscriptEditorDocument.attributed(layout.paragraphs, style: style) : nil
        )
    }

    nonisolated static func index(_ segments: [TranscriptSegment]) -> [TranscriptSegment.ID: TranscriptSegment] {
        Dictionary(segments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func land(_ built: Built, key: TranscriptEditorSource.Key, fresh: Bool, builtWith builtStyle: TranscriptEditorStyle) {
        guard let storage, let style else { return }
        pendingKey = nil
        builtKey = key
        layoutOptions = key.options
        let previous = segmentsByID
        segmentsByID = built.segments
        segmentList = built.list
        clearHighlight()
        if fresh, let text = built.text {
            layout = built.layout
            estimatedCache = [:]
            withPatching {
                storage.setAttributedString(text)
                textView.setSelectedRange(NSRange(location: 0, length: 0))
            }
            scrollView.contentView.scroll(to: .zero)
            reindex()
            if builtStyle != style { restyle() }
            landWhereItWasRead()
        } else {
            let changed = built.segments.compactMap { id, segment in
                previous[id]?.words?.map(\.estimated) == segment.words?.map(\.estimated) ? nil : id
            }
            for id in changed { estimatedCache[id] = nil }
            patch(to: built.layout, style: style)
            if changed.count > 100 { redrawDecor() } else { invalidateLayout(of: changed) }
        }
        restylePending = false
        highlight(currentSegmentID)
    }

    private func patch(to next: TranscriptEditorLayout, style: TranscriptEditorStyle) {
        guard let storage else { return }
        let hunks = TranscriptEditorPatch.hunks(from: paragraphs, to: next.paragraphs)
        guard !hunks.isEmpty else {
            layout = next
            return
        }
        let newStarts = TranscriptEditorDocument.paragraphStarts(next.paragraphs)
        let origin = scrollView.contentView.bounds.origin
        let string = storage.string as NSString
        let replacements = TranscriptEditorPatch.replacements(hunks, oldStarts: starts).map {
            (range: $0.range, text: TranscriptEditorDocument.attributed(next.paragraphs[$0.paragraphs], style: style))
        }
        let sameText = replacements.allSatisfy { string.substring(with: $0.range) == $0.text.string }
        let sameWords = sameText || replacements.allSatisfy {
            TranscriptEditorPatch.visible(string.substring(with: $0.range)) == TranscriptEditorPatch.visible($0.text.string)
        }
        let selection = textView.selectedRange()
        let base = replacements.first?.range.location ?? 0
        let ends = sameWords && !sameText
            ? (TranscriptEditorPatch.anchor(selection.location, from: base, in: string),
               TranscriptEditorPatch.anchor(NSMaxRange(selection), from: base, in: string))
            : nil
        withPatching {
            storage.beginEditing()
            for replacement in replacements.reversed() {
                if string.substring(with: replacement.range) == replacement.text.string {
                    setAttributes(of: replacement.text, at: replacement.range.location)
                } else {
                    storage.replaceCharacters(in: replacement.range, with: replacement.text)
                }
            }
            storage.endEditing()
            for hunk in hunks { estimatedCache.removeAll(ids: paragraphs[hunk.old].flatMap(\.pieces).map(\.id)) }
            layout = next
            reindex()
            let text = storage.string as NSString
            let length = max(storage.length - 1, 0)
            if sameText {
            } else if let ends {
                let low = selection.location < base ? selection.location : TranscriptEditorPatch.location(of: ends.0, from: base, in: text)
                let high = NSMaxRange(selection) < base ? NSMaxRange(selection) : TranscriptEditorPatch.location(of: ends.1, from: base, in: text)
                let from = min(low, length)
                textView.setSelectedRange(NSRange(location: from, length: max(min(high, length) - from, 0)))
            } else {
                let caret = hunks.first.map { newStarts[$0.new.lowerBound] } ?? 0
                textView.setSelectedRange(NSRange(location: min(caret, length), length: 0))
            }
        }
        for hunk in hunks {
            invalidateLayout(NSRange(location: newStarts[hunk.new.lowerBound], length: newStarts[hunk.new.upperBound] - newStarts[hunk.new.lowerBound]))
        }
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func setAttributes(of text: NSAttributedString, at location: Int) {
        guard let storage else { return }
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, run, _ in
            storage.setAttributes(attributes, range: NSRange(location: location + run.location, length: run.length))
        }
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
        restylePending = false
        withPatching {
            storage.beginEditing()
            setAttributes(of: fresh, at: 0)
            storage.endEditing()
        }
        placeTop()
        redrawDecor()
    }

    private func reindex() {
        starts = TranscriptEditorDocument.paragraphStarts(paragraphs)
        pieceParagraph = [:]
        pieceParagraph.reserveCapacity(segmentsByID.count)
        for (index, paragraph) in paragraphs.enumerated() {
            for piece in paragraph.pieces { pieceParagraph[piece.id] = index }
        }
        placeTop()
        paintFind()
    }

    private func reindex(replacing old: Range<Int>, with new: Range<Int>, previous: [TranscriptEditorParagraph]) {
        var next = Array(starts[...old.lowerBound])
        next.reserveCapacity(starts.count + new.count - old.count)
        for index in new { next.append(next[next.count - 1] + paragraphs[index].length) }
        let delta = next[next.count - 1] - starts[old.upperBound]
        next += starts[(old.upperBound + 1)...].lazy.map { $0 + delta }
        starts = next
        for paragraph in previous[old] {
            for piece in paragraph.pieces { pieceParagraph[piece.id] = nil }
        }
        if new.count != old.count {
            for index in new.upperBound..<paragraphs.count {
                for piece in paragraphs[index].pieces { pieceParagraph[piece.id] = index }
            }
        }
        for index in new {
            for piece in paragraphs[index].pieces { pieceParagraph[piece.id] = index }
        }
        if old.lowerBound == 0 { placeTop() }
        let range = NSRange(location: starts[new.lowerBound], length: starts[new.upperBound] - starts[new.lowerBound])
        invalidateLayout(range)
        if !find.matches.isEmpty { paintFind(in: range) }
    }

    func segmentRange(_ id: TranscriptSegment.ID) -> NSRange? {
        guard let index = pieceParagraph[id], index < paragraphs.count, index + 1 < starts.count else { return nil }
        var location = starts[index]
        for (offset, piece) in paragraphs[index].pieces.enumerated() {
            let length = (offset > 0 ? 1 : 0) + piece.text.utf16.count
            if piece.id == id { return NSRange(location: location, length: length) }
            location += length
        }
        return nil
    }

    private func estimated(for id: TranscriptSegment.ID) -> [NSRange] {
        if let cached = estimatedCache[id] { return cached }
        var runs: [NSRange] = []
        if let segment = segmentsByID[id], let words = segment.words, words.contains(where: { $0.estimated == true }) {
            runs = TranscriptEditorDocument.estimatedRuns(in: segment.text.trimmingCharacters(in: .whitespacesAndNewlines), words: words)
        }
        estimatedCache[id] = runs
        return runs
    }

    func estimatedRanges(in text: NSAttributedString, range: NSRange) -> [NSRange] {
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: text.length))
        guard clamped.length > 0 else { return [] }
        let string = text.string as NSString
        var out: [NSRange] = []
        text.enumerateAttribute(.parolaSegment, in: clamped) { value, piece, _ in
            guard let id = value as? TranscriptSegment.ID else { return }
            let local = estimated(for: id)
            guard !local.isEmpty else { return }
            var run = NSRange()
            _ = text.attribute(.parolaSegment, at: piece.location, longestEffectiveRange: &run, in: NSRange(location: 0, length: text.length))
            let lead = run.length > 0 && string.character(at: run.location) == 0x20 ? 1 : 0
            for part in local {
                let absolute = NSRange(location: run.location + lead + part.location, length: part.length)
                let hit = NSIntersectionRange(NSIntersectionRange(absolute, run), clamped)
                if hit.length > 0 { out.append(hit) }
            }
        }
        return out
    }

    private func invalidateLayout(_ range: NSRange) {
        guard let storage, let layout = textView.textLayoutManager, storage.length > 0,
              let textRange = textRange(NSIntersectionRange(range, NSRange(location: 0, length: storage.length))) else { return }
        layout.invalidateLayout(for: textRange)
    }

    private func invalidateLayout(of ids: [TranscriptSegment.ID]) {
        guard !ids.isEmpty else { return }
        for id in ids { if let range = segmentRange(id) { invalidateLayout(range) } }
        textView.needsDisplay = true
    }

    // MARK: - Find

    private func paintFind(in range: NSRange? = nil) {
        guard let layout = textView.textLayoutManager, let storage else { return }
        let whole = NSRange(location: 0, length: storage.length)
        let area = range.map { NSIntersectionRange($0, whole) } ?? whole
        if let area = textRange(area) { layout.removeRenderingAttribute(.backgroundColor, for: area) }
        if let old = paintedCurrent, range == nil || NSIntersectionRange(old, area).length > 0 {
            if let text = textRange(old) { layout.removeRenderingAttribute(.foregroundColor, for: text) }
            paintedCurrent = nil
            paintKaraoke()
        }
        guard !find.matches.isEmpty else { return }
        let mapped = TranscriptEditorDocument.matchRanges(find.matches, segments: segmentsByID, ranges: segmentRange)
        for (id, match) in mapped where range == nil || NSIntersectionRange(match, area).length > 0 {
            paint(match, current: id == find.currentID)
        }
        paintCurrentInk()
    }

    private func paint(_ match: NSRange, current: Bool) {
        guard let layout = textView.textLayoutManager, let range = textRange(match) else { return }
        let color = TranscriptTextConversion.nsColor(current ? DS.Color.findCurrent : DS.Color.findMatch)
        layout.removeRenderingAttribute(.backgroundColor, for: range)
        layout.addRenderingAttribute(.backgroundColor, value: color, for: range)
        if current { paintedCurrent = match }
    }

    private func repaintCurrent(from old: TranscriptMatch.ID?) {
        func mapped(_ id: TranscriptMatch.ID?) -> NSRange? {
            guard let id, let match = find.matches.first(where: { $0.id == id }) else { return nil }
            return TranscriptEditorDocument.matchRanges([match], segments: segmentsByID, ranges: segmentRange).first?.range
        }
        if let range = mapped(old) {
            if let text = textRange(range) { textView.textLayoutManager?.removeRenderingAttribute(.foregroundColor, for: text) }
            paint(range, current: false)
            paintedCurrent = nil
            paintKaraoke()
        }
        if let range = mapped(find.currentID) {
            paint(range, current: true)
            paintCurrentInk()
        }
    }

    private func paintCurrentInk() {
        guard let paintedCurrent, let range = textRange(paintedCurrent) else { return }
        textView.textLayoutManager?.addRenderingAttribute(.foregroundColor, value: TranscriptTextConversion.nsColor(DS.Color.findCurrentInk), for: range)
    }

    private func scrollToCurrentMatch() {
        guard let paintedCurrent else { return }
        textView.scrollRangeToVisible(paintedCurrent)
    }

    // The layout that goes away notes its place as it does, a turn after this one is made.
    private func landWhereItWasRead() {
        landing?.cancel()
        landing = Task { [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self else { return }
            textView.window?.makeFirstResponder(textView)
            guard let place = takePlace(), let index = pieceParagraph[place.segmentID], let range = segmentRange(place.segmentID).map(trimmedLead) else { return }
            textView.setSelectedRange(NSRange(location: range.location, length: 0))
            let clip = scrollView.contentView
            let heading = paragraphs[index].heading == nil ? 0 : style.map { $0.spacingBefore(paragraphs[index]) } ?? 0
            // TextKit guesses the height of the text above until it is near, so the line moves as the view gets there.
            for _ in 0..<4 {
                guard let line = lineRect(at: place.atTop ? starts[index] : range.location) else { return }
                let above = place.atTop ? heading + DS.Spacing.small : (clip.bounds.height - line.height) / 2
                let y = max(line.minY - above, 0)
                guard abs(clip.bounds.minY - y) > 1 else { return }
                clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
                scrollView.reflectScrolledClipView(clip)
                textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
            }
        }
    }

    /// The first segment in view, for the layout that comes next; none at the very top.
    var firstSegmentInView: TranscriptSegment.ID? {
        let top = scrollView.contentView.documentVisibleRect.minY
        guard top > textView.topInset else { return nil }
        let point = CGPoint(x: textView.textContainerOrigin.x + 1, y: top + (style?.textLine ?? 0) / 2)
        return textView.segmentID(atCharacter: textView.characterIndexForInsertion(at: point))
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
            guard !endBurst(.leftEditing), let last = lastUpdate else { return }
            update(source: last.source, style: last.style, decor: last.decor, current: currentSegmentID, find: find, follows: follows)
        }
    }

    @discardableResult
    func endBurst(_ reason: TranscriptEditorBurst.End) -> Bool {
        idleTask?.cancel()
        idleTask = nil
        typingSince = nil
        guard burst.isOpen, !patching, let storage else { return false }
        if textView.hasMarkedText() {
            guard reason != .idle else {
                scheduleIdle()
                return false
            }
            textView.unmarkText()
        }
        if textView.isWritingToolsActive, reason != .leftEditing {
            scheduleIdle()
            return false
        }
        guard let taken = burst.take() else { return false }
        let string = storage.string as NSString
        let awaitsWord = reason == .idle && TranscriptEditorBurst.awaitsWord(selection: textView.selectedRange(), in: string)
        defer { if awaitsWord { reopenGap() } }
        let storageStarts = localStorageStarts(around: taken.range, in: string) ?? Self.paragraphStarts(of: string)
        guard let span = Self.span(of: taken.range, storageStarts: storageStarts, mirrorCount: paragraphs.count) else {
            resetToMirror()
            return false
        }
        let cursor = layout.cursors[span.mirror.lowerBound]
        let outcome = commit(TranscriptEditorCommit(
            entryID: builtKey?.entryID, runs: runs(span, starts: storageStarts, touched: taken.ids),
            layout: layoutOptions, actionName: Self.actionName(reason, typed: taken.typed),
            basis: segmentList, resume: TranscriptTextReconcile.Resume(index: cursor.segment, walker: cursor.walker)
        ))
        guard let outcome else {
            settle(to: layout, hunks: [.init(old: span.mirror.lowerBound..<(span.mirror.upperBound + 1), new: span.mirror.lowerBound..<(span.mirror.upperBound + 1))],
                   span: span, storageStarts: storageStarts, local: true)
            return false
        }
        let openings = builtKey?.openings ?? [:]
        let old = segmentList
        segmentList = outcome.segments
        if let relaid = TranscriptEditorDocument.relaid(
            layout, from: old, to: outcome.segments, span: span.mirror, options: layoutOptions, chapterOpenings: openings
        ) {
            reindexSegments(old: old, oldLayout: layout, hunk: relaid.old, new: outcome.segments, newLayout: relaid.layout, newHunk: relaid.new)
            settle(to: relaid.layout, hunks: [.init(old: relaid.old, new: relaid.new)], span: span, storageStarts: storageStarts, local: true)
        } else {
            let next = TranscriptEditorDocument.layout(segments: outcome.segments, options: layoutOptions, chapterOpenings: openings)
            segmentsByID = Self.index(outcome.segments)
            estimatedCache = [:]
            let marked = paragraphs.enumerated().map { Marked(paragraph: $1, dirty: span.mirror.contains($0)) }
            let hunks = TranscriptEditorPatch.hunks(from: marked, to: next.paragraphs.map { Marked(paragraph: $0, dirty: false) })
            settle(to: next, hunks: hunks, span: span, storageStarts: storageStarts, local: false)
        }
        for notice in outcome.notices {
            if case .merged(let ids) = notice, let survivor = ids.first { showMergedHint(at: survivor) }
        }
        return true
    }

    // The commit tidied away the space just typed; without it the next word would grow onto its neighbor.
    private func reopenGap() {
        guard let storage else { return }
        let string = storage.string as NSString
        let selection = textView.selectedRange()
        guard selection.length == 0, selection.location > 0, selection.location < string.length,
              !TranscriptEditorBurst.awaitsWord(selection: selection, in: string) else { return }
        let location = string.character(at: selection.location - 1) == 0x20 ? selection.location - 1 : selection.location
        guard let index = TranscriptEditorBurst.typingIndex(selection: NSRange(location: location, length: 0), in: string) else { return }
        storage.replaceCharacters(in: NSRange(location: location, length: 0), with: NSAttributedString(
            string: " ", attributes: storage.attributes(at: index, effectiveRange: nil)
        ))
        textView.setSelectedRange(NSRange(location: location + 1, length: 0))
    }

    private func reindexSegments(
        old: [TranscriptSegment], oldLayout: TranscriptEditorLayout, hunk: Range<Int>,
        new: [TranscriptSegment], newLayout: TranscriptEditorLayout, newHunk: Range<Int>
    ) {
        func window(_ layout: TranscriptEditorLayout, _ range: Range<Int>, count: Int) -> Range<Int> {
            let low = range.lowerBound < layout.cursors.count ? layout.cursors[range.lowerBound].segment : count
            let high = range.upperBound < layout.cursors.count ? layout.cursors[range.upperBound].segment : count
            return min(low, count)..<max(min(high, count), min(low, count))
        }
        for segment in old[window(oldLayout, hunk, count: old.count)] {
            segmentsByID[segment.id] = nil
            estimatedCache[segment.id] = nil
        }
        for segment in new[window(newLayout, newHunk, count: new.count)] {
            segmentsByID[segment.id] = segment
            estimatedCache[segment.id] = nil
        }
    }

    static func actionName(_ reason: TranscriptEditorBurst.End, typed: Bool) -> String {
        switch reason {
        case .split: String(localized: "Split Paragraph")
        case .join: String(localized: "Join Paragraphs")
        case .paste: String(localized: "Paste")
        default: typed ? String(localized: "Typing") : String(localized: "Delete")
        }
    }

    struct Span: Equatable {
        let storage: ClosedRange<Int>
        let mirror: ClosedRange<Int>

        var shift: Int { storage.upperBound - mirror.upperBound }

        func storageIndex(ofMirror index: Int) -> Int {
            index <= mirror.lowerBound ? index : index + shift
        }
    }

    nonisolated static func span(of range: NSRange, storageStarts starts: [Int], mirrorCount: Int) -> Span? {
        let count = starts.count - 1
        guard count > 0 else { return nil }
        let low = paragraph(containing: range.location, starts: starts)
        let high = paragraph(containing: NSMaxRange(range), starts: starts)
        let mirrorHigh = high - (count - mirrorCount)
        guard mirrorHigh >= low, mirrorHigh < mirrorCount, high < count else { return nil }
        return Span(storage: low...high, mirror: low...mirrorHigh)
    }

    private func localStorageStarts(around range: NSRange, in string: NSString) -> [Int]? {
        let count = starts.count - 1
        guard count > 0, let total = starts.last else { return nil }
        let delta = string.length - total
        let oldEnd = NSMaxRange(range) - delta
        guard range.location >= 0, oldEnd >= range.location else { return nil }
        let low = Self.paragraph(containing: min(range.location, total - 1), starts: starts)
        let high = max(low, Self.paragraph(containing: min(max(oldEnd, range.location), total - 1), starts: starts))
        let regionStart = starts[low]
        let regionEnd = starts[high + 1] + delta
        guard regionStart <= regionEnd, regionEnd <= string.length else { return nil }
        var out = Array(starts[...low])
        var location = regionStart
        while location < regionEnd {
            let newline = string.range(of: "\n", options: .literal, range: NSRange(location: location, length: regionEnd - location))
            guard newline.location != NSNotFound else { return nil }
            location = NSMaxRange(newline)
            out.append(location)
        }
        guard out.last == regionEnd else { return nil }
        out += starts[(high + 2)...].lazy.map { $0 + delta }
        return out.last == string.length ? out : nil
    }

    private func runs(_ span: Span, starts: [Int], touched: Set<TranscriptSegment.ID>) -> [TranscriptTextRun] {
        guard let storage else { return [] }
        let pieces = paragraphs[span.mirror].flatMap { $0.pieces.map(\.id) }
        let order = Dictionary(pieces.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        var read: [[TranscriptTextRun]] = span.storage.map { index in
            TranscriptEditorDocument.runs(of: storage, in: NSRange(location: starts[index], length: starts[index + 1] - starts[index])).map {
                TranscriptTextRun(segmentID: $0.segmentID, text: $0.text, paragraph: index, speaker: $0.speaker)
            }
        }
        let present = Set(read.joined().map(\.segmentID))
        let speaker = paragraphs[span.mirror.lowerBound].speaker
        read[0] += pieces.filter { touched.contains($0) && !present.contains($0) }.map {
            TranscriptTextRun(segmentID: $0, text: "", paragraph: span.storage.lowerBound, speaker: speaker)
        }
        return read.flatMap { paragraph in
            paragraph.enumerated()
                .sorted { (order[$0.element.segmentID] ?? .max, $0.offset) < (order[$1.element.segmentID] ?? .max, $1.offset) }
                .map(\.element)
        }
    }

    private struct Marked: Hashable {
        let paragraph: TranscriptEditorParagraph
        let dirty: Bool
    }

    private func settle(
        to next: TranscriptEditorLayout, hunks: [TranscriptEditorPatch.Hunk], span: Span, storageStarts: [Int], local: Bool
    ) {
        guard let storage, let style else { return }
        func location(_ mirror: Int) -> Int { storageStarts[span.storageIndex(ofMirror: mirror)] }
        let caret = textView.selectedRange().location
        let base = hunks.first.map { location($0.old.lowerBound) } ?? 0
        let end = hunks.last.map { location($0.old.upperBound) } ?? 0
        let anchor = (base...max(base, end)).contains(caret) ? TranscriptEditorPatch.anchor(caret, from: base, in: storage.string as NSString) : nil
        let oldLength = storage.length
        let previous = paragraphs
        var replaced = false
        withPatching {
            storage.beginEditing()
            for hunk in hunks.reversed() {
                let range = NSRange(location: location(hunk.old.lowerBound), length: location(hunk.old.upperBound) - location(hunk.old.lowerBound))
                let text = TranscriptEditorDocument.attributed(next.paragraphs[hunk.new], style: style)
                if (storage.string as NSString).substring(with: range) == text.string {
                    setAttributes(of: text, at: range.location)
                    continue
                }
                storage.replaceCharacters(in: range, with: text)
                replaced = true
            }
            storage.endEditing()
            layout = next
            if local, let hunk = hunks.first, hunks.count == 1 {
                reindex(replacing: hunk.old, with: hunk.new, previous: previous)
            } else {
                reindex()
            }
            if replaced {
                let moved = anchor.map { TranscriptEditorPatch.location(of: $0, from: base, in: storage.string as NSString) }
                    ?? (caret < base ? caret : caret + storage.length - oldLength)
                textView.setSelectedRange(NSRange(location: min(moved, max(storage.length - 1, 0)), length: 0))
            }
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
        let began = typingSince ?? now()
        typingSince = began
        let longest = began + TranscriptEditorBurst.longest
        idleTask = Task { [weak self, wait = min(TranscriptEditorBurst.quiet, max(longest - now(), 0))] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self, burst.isDue(at: now()) || now() >= longest else { return }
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
        guard let range = segmentRange(id).map(trimmedLead), let layout = textView.textLayoutManager,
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
        let next = id.flatMap(segmentRange).map(trimmedLead)
        guard next != highlighted else { return }
        clearHighlight()
        highlighted = next
        paintKaraoke()
        paintCurrentInk()
        if let next, follows, !burst.isOpen { follow(next) }
    }

    private func follow(_ range: NSRange) {
        guard let rect = lineRect(at: range.location) else { return }
        let clip = scrollView.contentView
        let visible = clip.documentVisibleRect
        let sentence = rect.offsetBy(dx: 0, dy: -visible.minY)
        guard ReadingFollowRules.needsScroll(sentence: sentence, viewport: visible.size) else { return }
        let target = ReadingFollowRules.offset(placing: sentence, viewport: visible.size, visibleTop: visible.minY)
        let limit = max(textView.frame.height - visible.height, 0)
        clip.scroll(to: CGPoint(x: visible.minX, y: min(target, limit)))
        scrollView.reflectScrolledClipView(clip)
    }

    func lineRect(at location: Int) -> CGRect? {
        guard let layout = textView.textLayoutManager, let range = textRange(NSRange(location: location, length: 0)) else { return nil }
        layout.ensureLayout(for: NSTextRange(location: range.location))
        var line: CGRect?
        layout.enumerateTextSegments(in: NSTextRange(location: range.location), type: .standard, options: []) { _, frame, _, _ in
            line = frame
            return false
        }
        return line.map { $0.offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y) }
    }

    private func paintKaraoke() {
        guard let highlighted, let range = textRange(highlighted), let color = decor?.look.highlight else { return }
        textView.textLayoutManager?.addRenderingAttribute(.foregroundColor, value: color, for: range)
    }

    private func clearHighlight() {
        guard let highlighted else { return }
        self.highlighted = nil
        guard let range = textRange(highlighted) else { return }
        textView.textLayoutManager?.removeRenderingAttribute(.foregroundColor, for: range)
    }

    private func trimmedLead(_ range: NSRange) -> NSRange {
        guard range.location > 0, let storage, range.length > 0, range.location < storage.length,
              (storage.string as NSString).character(at: range.location) == 0x20 else { return range }
        return NSRange(location: range.location + 1, length: range.length - 1)
    }

    func textRange(_ range: NSRange) -> NSTextRange? {
        guard let layout = textView.textLayoutManager, let storage, NSMaxRange(range) <= storage.length,
              let start = layout.location(layout.documentRange.location, offsetBy: range.location),
              let end = layout.location(start, offsetBy: range.length) else { return nil }
        return NSTextRange(location: start, end: end)
    }

    // MARK: - Accessibility

    func turns() -> [TranscriptEditorTurn] {
        paragraphs.indices.compactMap { index in
            let paragraph = paragraphs[index]
            guard paragraph.heading != nil, index + 1 < starts.count else { return nil }
            let time = Timecode.format(paragraph.start, milliseconds: false)
            return TranscriptEditorTurn(
                range: NSRange(location: starts[index], length: starts[index + 1] - starts[index]),
                label: [paragraph.heading?.label, time].compactMap { $0 }.joined(separator: ", ")
            )
        }
    }

    private func announceTurn() {
        guard !burst.isOpen, textView.selectedRange().length == 0, starts.count > 1, !paragraphs.isEmpty else { return }
        var index = Self.paragraph(containing: textView.selectedRange().location, starts: starts)
        while index > 0, paragraphs[index].heading?.label == nil { index -= 1 }
        guard index < paragraphs.count, let label = paragraphs[index].heading?.label else { return }
        let start = paragraphs[index].start
        defer { lastTurnStart = start }
        guard let last = lastTurnStart, last != start else { return }
        if let announce {
            announce(label)
        } else {
            NSAccessibility.post(element: textView, notification: .announcementRequested, userInfo: [.announcement: label])
        }
    }

    // MARK: - Reading back

    func turnText(containing id: TranscriptSegment.ID) -> String {
        guard let index = pieceParagraph[id], index < paragraphs.count else { return "" }
        let paragraph = paragraphs[index]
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
        let estimated = estimatedRanges(in: text, range: NSRange(location: 0, length: text.length))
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
        guard mark != nil || !stars.isEmpty || !estimated.isEmpty else { return nil }
        var drawn = TranscriptEditorDecor(look: decor.look)
        drawn.starOffsets = stars
        drawn.estimated = estimated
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

/// Where the reader was in the layout the editor takes the place of.
struct TranscriptEditorPlace: Equatable {
    let segmentID: TranscriptSegment.ID
    var atTop = false
}

struct TranscriptEditorTurn: Equatable {
    let range: NSRange
    let label: String
}

struct TranscriptEditorFindInputs: Equatable {
    var matches: [TranscriptMatch] = []
    var currentID: TranscriptMatch.ID?
}

struct TranscriptEditorCommit {
    let entryID: LibraryEntry.ID?
    let runs: [TranscriptTextRun]
    let layout: TranscriptParagraphBuilder.Options
    let actionName: String
    var basis: [TranscriptSegment]?
    var resume: TranscriptTextReconcile.Resume?
}

extension Dictionary {
    fileprivate mutating func removeAll(ids: [Key]) {
        for id in ids { self[id] = nil }
    }
}

extension TranscriptEditorController: NSTextViewDelegate {
    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
        guard !patching else { return true }
        guard let replacementString, let storage else { return true }
        let string = storage.string as NSString
        guard NSMaxRange(range) <= string.length else { return false }
        if range.length > 0, NSMaxRange(range) == string.length, !replacementString.hasSuffix("\n") { return false }
        burst.touched(TranscriptEditorBurst.ids(in: storage, range: range), inserting: !replacementString.isEmpty)
        guard self.textView.pendingEnd == nil else { return true }
        if replacementString.rangeOfCharacter(from: .newlines) != nil {
            endAfterChange = .split
        } else if string.rangeOfCharacter(from: .newlines, options: [], range: range).location != NSNotFound
                    || TranscriptEditorBurst.deletionCrossesBoundary(range, in: storage) {
            endAfterChange = .crossedBoundary
        }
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
        guard let length = storage?.length, length > 0, NSMaxRange(new) >= length else { return new }
        let location = min(new.location, length - 1)
        return NSRange(location: location, length: length - 1 - location)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !patching, self.textView.pendingEnd == nil else { return }
        if burst.endsOnSelection(self.textView.selectedRange()), endAfterChange == nil { endBurst(.caretJump) }
        updateTypingAttributes()
        announceTurn()
    }

    func textViewWritingToolsDidEnd(_ textView: NSTextView) {
        endBurst(.paste)
    }
}

extension TranscriptEditorController: NSTextStorageDelegate {
    nonisolated func textStorage(
        _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        // `assumeIsolated` runs the closure here and now, on the main thread or not at all, so the storage never changes thread.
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
        // `assumeIsolated` runs the closure here and now, on the main thread or not at all, so the element never changes thread.
        nonisolated(unsafe) let element = textElement
        fragment.decor = MainActor.assumeIsolated { decor(for: element) }
        return fragment
    }
}

struct TranscriptEditorActions {
    var heading: (TranscriptEditorHeadingHit) -> Void
    var seek: (TranscriptSegment.ID) -> Void
    var menu: (TranscriptTextMenuContext, TranscriptSegment.ID?, Set<TranscriptSegment.ID>, String) -> [[MenuActionItem]]
    var commit: (TranscriptEditorCommit) -> TranscriptTextReconcile.Outcome? = { _ in nil }
    var attach: (TranscriptEditorController) -> Void = { _ in }
    var scrolled: () -> Void = {}
    var takePlace: () -> TranscriptEditorPlace? = { nil }
    var leave: (TranscriptSegment.ID?) -> Void = { _ in }
    var done: () -> Void = {}
    var copying: TranscriptCopying?
}

struct TranscriptEditorView: NSViewRepresentable {
    let source: TranscriptEditorSource
    let style: TranscriptEditorStyle
    let decor: TranscriptEditorDecorInputs
    let currentSegmentID: TranscriptSegment.ID?
    var find = TranscriptEditorFindInputs()
    var follows = false
    let columnWidth: CGFloat
    let handlers: TranscriptEditorActions
    var leaf = "Editor.Text"
    var defaults: UserDefaults = .standard
    var checksSpelling = false
    var spellingToggled: (Bool) -> Void = { _ in }

    func makeCoordinator() -> TranscriptEditorController {
        TranscriptEditorController(defaults: defaults)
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
                if case .speaker(let label, let segmentID, let rect) = hit {
                    handlers.heading(.speaker(label: label, segmentID: segmentID, rect: controller.hostRect(rect)))
                } else {
                    handlers.heading(hit)
                }
            },
            seek: handlers.seek,
            menu: { [weak controller] context, id, ids in
                handlers.menu(context, id, ids, id.flatMap { controller?.turnText(containing: $0) } ?? "")
            },
            copying: handlers.copying
        )
        controller.commit = handlers.commit
        controller.userScrolled = handlers.scrolled
        controller.takePlace = handlers.takePlace
        controller.leave = handlers.leave
        controller.textView.done = handlers.done
        handlers.attach(controller)
        controller.textView.columnWidth = columnWidth
        controller.textView.spellingToggled = spellingToggled
        if controller.textView.isContinuousSpellCheckingEnabled != checksSpelling { controller.textView.checksSpelling(checksSpelling) }
        controller.update(source: source, style: style, decor: decor, current: currentSegmentID, find: find, follows: follows)
        let identifier = (context.environment.accessibilityIdentifierPath + [leaf]).joined(separator: ".")
        if controller.textView.accessibilityIdentifier() != identifier { controller.textView.setAccessibilityIdentifier(identifier) }
    }

    static func dismantleNSView(_ view: NSScrollView, coordinator: TranscriptEditorController) {
        coordinator.endBurst(.leftEditing)
        coordinator.leave(coordinator.firstSegmentInView)
        coordinator.tearDown()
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
        let segmentID: TranscriptSegment.ID?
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
            find: TranscriptEditorFindInputs(matches: host.find.matches, currentID: host.find.currentMatch?.id),
            follows: host.playback.isPlaying && host.playback.following && model.readingHighlights() == nil,
            columnWidth: textStep.measure,
            handlers: handlers(segments: segments),
            defaults: model.defaults,
            checksSpelling: model.transcriptChecksSpelling,
            spellingToggled: { [model] in model.transcriptChecksSpelling = $0 }
        )
        .overlay(alignment: .topLeading) { assignAnchor }
        .onTranscriptReplaced {
            renamingSpeaker = nil
            assigning = nil
        }
        .alert("Rename speaker", isPresented: isRenamingSpeaker, presenting: renamingSpeaker) { current in
            TextField("Name", text: $draftSpeakerName)
            Button("Cancel", role: .cancel) { renamingSpeaker = nil }
            Button("Rename") {
                let trimmed = draftSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines)
                renamingSpeaker = nil
                model.peopleController.renameSpeakerLabel(current, to: trimmed)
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
            timeFont: model.settings.monospacedTimestamps ? .monospacedSystemFont(ofSize: timeSize, weight: .regular) : .systemFont(ofSize: timeSize),
            timestampsShown: model.settings.transcriptTimestamps.shown
        )
    }

    private var decorInputs: TranscriptEditorDecorInputs {
        let _ = model.themeRevision
        let host = host
        return TranscriptEditorDecorInputs(
            favorites: host.favorites,
            chapters: host.chapters,
            timestamps: model.settings.transcriptTimestamps,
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
                case .speaker(let label, let segmentID, let rect):
                    guard host.isEditable else { return }
                    assigning = Assigning(label: label, segmentID: segmentID, rect: rect)
                case .turnTime(let id):
                    host.playback.chooseSegment(id: id)
                case .chapterTime(let id):
                    guard let chapter = host.chapters.first(where: { $0.id == id }) else { return }
                    host.playback.seekAndPlay(seconds: chapter.start)
                }
            },
            seek: { id in host.playback.chooseSegment(id: id) },
            menu: { context, id, ids, turnText in
                var groups = ParagraphMenu(
                    segment: id.flatMap { id in host.transcript?.segments.first { $0.id == id } },
                    context: context,
                    turnText: turnText,
                    isOneVoice: host.speakers.count < 2,
                    host: host,
                    model: model,
                    offersEdit: false
                ).groups
                if host.isEditable, !ids.isEmpty { groups.append([Self.assignItem(ids: ids, model: model)]) }
                return groups
            },
            commit: { change in
                model.commitTranscriptText(
                    entryID: change.entryID, runs: change.runs, layout: change.layout, actionName: change.actionName,
                    basis: change.basis, resume: change.resume
                )
            },
            attach: { controller in
                let owner = ObjectIdentifier(controller)
                guard model.transcriptTextFlush?.owner != owner else { return }
                model.transcriptTextFlush = TranscriptTextFlush(owner: owner) { [weak controller] in controller?.endBurst(.leftEditing) }
                controller.detach = {
                    if model.transcriptTextFlush?.owner == owner { model.transcriptTextFlush = nil }
                }
            },
            scrolled: { host.playback.suspendFollowing() },
            takePlace: {
                let picked = host.playback.takeLayoutSelection(in: host.entryID).first
                let top = host.playback.takeLayoutAnchor(in: host.entryID)
                if let id = picked ?? host.playback.currentSegmentID { return TranscriptEditorPlace(segmentID: id) }
                return top.map { TranscriptEditorPlace(segmentID: $0, atTop: true) }
            },
            leave: { host.playback.noteLayoutAnchor($0, in: host.entryID) },
            done: { model.setEditingTranscriptText(false) },
            copying: .hiding(of: { host.transcript }, from: model)
        )
    }

    static func assignItem(ids: Set<TranscriptSegment.ID>, model: AppModel) -> MenuActionItem {
        let choices = model.peopleController.segmentSpeakerChoices(peopleLimit: 10)
        return MenuActionItem(
            id: "assignSpeaker", title: Text("Assign Speaker"), symbol: "person.crop.circle",
            submenu: AnyView(Group {
                ForEach(choices.speakers, id: \.self) { name in
                    Button(name) { model.assignSpeaker(name, toSegmentIDs: ids) }
                }
                if !choices.speakers.isEmpty { Divider() }
                ForEach(choices.people.top) { person in
                    Button(person.name) { model.assignSpeaker(person.name, toSegmentIDs: ids) }
                }
                MorePeopleMenu(people: choices.people.more) { model.assignSpeaker($0.name, toSegmentIDs: ids) }
                Divider()
                Button("No Speaker") { model.assignSpeaker(nil, toSegmentIDs: ids) }
            }),
            leaf: "Editor.MenuItem.AssignSpeaker"
        )
    }

    @ViewBuilder
    private var assignAnchor: some View {
        if let assigning {
            Color.clear
                .frame(width: max(assigning.rect.width, 1), height: max(assigning.rect.height, 1))
                .offset(x: assigning.rect.minX, y: assigning.rect.minY)
                .popover(isPresented: isAssigning, arrowEdge: .bottom) {
                    AssignSpeakerPopover(label: assigning.label, turnAt: assigning.segmentID) {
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
