import AppKit
import ParolaCore
import SwiftUI

/// What the editor's text is built from; a new key rebuilds the paragraphs and patches the ones that differ.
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

/// What the headings and margin draw that the text does not hold; a change redraws them without touching the text.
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

/// The editor's text view and the paragraphs its storage mirrors.
@MainActor
final class TranscriptEditorController: NSObject {
    let scrollView: NSScrollView
    let textView: TranscriptEditorTextView

    private(set) var paragraphs: [TranscriptEditorParagraph] = []
    private var starts: [Int] = [0]
    /// Each segment's characters in the storage, the space before it included.
    private(set) var segmentRanges: [TranscriptSegment.ID: NSRange] = [:]
    /// The layout the storage was built with; the reconcile needs the same one.
    private(set) var layoutOptions = TranscriptParagraphBuilder.Options(showsSpeakers: false)
    private var builtKey: TranscriptEditorSource.Key?
    private var pendingKey: TranscriptEditorSource.Key?
    private var buildTask: Task<Void, Never>?
    private var style: TranscriptEditorStyle?
    private var decor: TranscriptEditorDecorInputs?
    private var highlighted: NSRange?
    private var currentSegmentID: TranscriptSegment.ID?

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
    }

    var storage: NSTextStorage? { textView.textStorage }

    func update(source: TranscriptEditorSource, style: TranscriptEditorStyle, decor: TranscriptEditorDecorInputs, current: TranscriptSegment.ID?) {
        let styleChanged = style != self.style
        let decorChanged = decor != self.decor
        self.style = style
        self.decor = decor
        currentSegmentID = current
        let key = source.key
        if key != builtKey, key != pendingKey {
            rebuild(source, style: style)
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

    /// Built off the main actor for a long transcript; the text is made only for a fresh load, a patch makes its own.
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
            storage.setAttributedString(text)
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            scrollView.contentView.scroll(to: .zero)
            reindex()
            if builtStyle != style { restyle() }
        } else {
            patch(to: built.paragraphs, style: style)
        }
        highlight(currentSegmentID)
    }

    /// Replaces only the paragraphs that differ; the selection and the scroll stay where they were.
    private func patch(to next: [TranscriptEditorParagraph], style: TranscriptEditorStyle) {
        guard let storage else { return }
        let hunks = TranscriptEditorPatch.hunks(from: paragraphs, to: next)
        guard !hunks.isEmpty else {
            paragraphs = next
            return
        }
        let oldStarts = starts
        let newStarts = TranscriptEditorDocument.paragraphStarts(next)
        let selection = textView.selectedRange()
        let origin = scrollView.contentView.bounds.origin
        storage.beginEditing()
        for replacement in TranscriptEditorPatch.replacements(hunks, oldStarts: oldStarts).reversed() {
            storage.replaceCharacters(
                in: replacement.range, with: TranscriptEditorDocument.attributed(next[replacement.paragraphs], style: style)
            )
        }
        storage.endEditing()
        paragraphs = next
        reindex()
        let low = TranscriptEditorPatch.mapped(selection.location, through: hunks, oldStarts: oldStarts, newStarts: newStarts)
        let high = TranscriptEditorPatch.mapped(NSMaxRange(selection), through: hunks, oldStarts: oldStarts, newStarts: newStarts)
        textView.setSelectedRange(NSRange(location: min(low, storage.length), length: max(min(high, storage.length) - low, 0)))
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// New fonts or gaps over the same characters, so the selection holds.
    private func restyle() {
        guard let storage, let style else { return }
        let fresh = TranscriptEditorDocument.attributed(paragraphs, style: style)
        guard fresh.string == storage.string else { return }
        storage.beginEditing()
        fresh.enumerateAttributes(in: NSRange(location: 0, length: fresh.length)) { attributes, range, _ in
            storage.setAttributes(attributes, range: range)
        }
        storage.endEditing()
        placeTop()
        redrawDecor()
    }

    private func reindex() {
        starts = TranscriptEditorDocument.paragraphStarts(paragraphs)
        segmentRanges = TranscriptEditorDocument.segmentRanges(paragraphs)
        placeTop()
    }

    /// TextKit keeps no gap above the first paragraph, so its heading is drawn in the inset.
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

    /// The runs of every paragraph `range` touches, whole paragraphs only, as the reconcile takes them.
    func runs(touching range: NSRange) -> [TranscriptTextRun] {
        guard let storage, storage.length > 0 else { return [] }
        let string = storage.string as NSString
        let clamped = NSRange(location: min(range.location, storage.length), length: 0)
        let whole = string.paragraphRange(for: NSUnionRange(clamped, NSRange(location: min(NSMaxRange(range), storage.length), length: 0)))
        return TranscriptEditorDocument.runs(of: storage, in: whole)
    }

    /// A paragraph's text with its speaker on the first line, for Copy Turn.
    func turnText(containing id: TranscriptSegment.ID) -> String {
        guard let paragraph = paragraphs.first(where: { $0.pieces.contains { $0.id == id } }) else { return "" }
        let body = paragraph.pieces.map(\.text).joined(separator: " ")
        return paragraph.heading?.label.map { $0 + "\n" + body } ?? body
    }

    /// A rectangle in the text view, in the scroll view's top-left space as SwiftUI places things.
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

/// What the pane does with heading clicks, ⌥-clicks and the right-click menu, which also gets the paragraph's text.
struct TranscriptEditorActions {
    var heading: (TranscriptEditorHeadingHit) -> Void
    var seek: (TranscriptSegment.ID) -> Void
    var menu: (TranscriptTextMenuContext, TranscriptSegment.ID?, String) -> [[MenuActionItem]]
}

/// The transcript as one text in an `NSTextView`, read-only for now; the reading view's fonts, column and colours.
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
        controller.textView.columnWidth = columnWidth
        controller.update(source: source, style: style, decor: decor, current: currentSegmentID)
        let identifier = (context.environment.accessibilityIdentifierPath + [leaf]).joined(separator: ".")
        if controller.textView.accessibilityIdentifier() != identifier { controller.textView.setAccessibilityIdentifier(identifier) }
    }
}

/// Edit mode's pane: the editor in place of the paragraphs, with the turn headings' popover and rename alert.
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
