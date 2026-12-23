import SwiftUI
import ParolaCore

struct SegmentsScroll: View {
    struct Derived {
        var pauseByPrev: [Int: Double] = [:]
        var confidenceByID: [Int: SegmentConfidence.Bucket] = [:]
        var visible: [TranscriptSegment] = []
        var chapterOpenings: [TranscriptSegment.ID: [Chapter.ID]] = [:]
    }

    /// What a derive was made from, so rows kept across a pane switch come back only for the same rows.
    private struct DerivedSource: Equatable {
        let entryID: LibraryEntry.ID?
        let segments: [TranscriptSegment]
        let shownSpeakers: Set<String>?
        let favoritesOnly: Bool
        let favorites: Set<Int>
        let chapters: [ContinuousChunks.ChapterStart]
    }

    private struct DerivedKey: Equatable {
        let transcriptVersion: Int
        let entryID: LibraryEntry.ID?
        let shownSpeakers: Set<String>?
        let favoritesOnly: Bool
        let favorites: Set<Int>
        let chapters: [ContinuousChunks.ChapterStart]
    }

    private struct QCKey: Equatable {
        let transcriptVersion: Int
        let entryID: LibraryEntry.ID?
        let enabled: Bool
        let captionLength: CaptionLength
    }

    /// Outside the card's own padding, so the lines start where the other layouts' text does.
    private static let margin = DS.Spacing.large - DS.Spacing.medium

    let host: TranscriptHost

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.transcriptTextStep) private var textStep
    @State private var hoveredSpeaker: String?
    @State private var derived = Derived()
    @State private var derivedSource: DerivedSource?
    @State private var qcByID: [Int: [SubtitleQC.Issue]] = [:]
    @State private var deriveTask: Task<Void, Never>?
    @State private var qcTask: Task<Void, Never>?
    @State private var qcEntryID: LibraryEntry.ID?
    @State private var scrollPosition = ScrollPosition()
    @State private var follow = ReadingFollowMetrics()
    @State private var playhead = ReadingFollowMetrics()
    @State private var readingWidth = ReadingWidth()
    @State private var visible = VisibleTargets()
    @State private var scrollHover = ScrollHover()
    @State private var selection = SegmentSelection()
    @State private var showsFocusRing = false
    @State private var rowsWindow = WindowAnchor()
    @FocusState private var focusedRow: Int?

    private var speakerFilterBinding: Binding<SpeakerFilter?> {
        Binding(get: { host.speakerFilter }, set: { host.speakerFilter = $0 })
    }

    private var speakerFilter: SpeakerFilter? {
        host.speakerFilter
    }

    var body: some View {
        let speakers = host.speakers
        let sideBySide = model.settings.translationSideBySide && host.transcript?.translation != nil
        let layout = readingWidth.layout(step: textStep, sideBySide: sideBySide)
        ScrollViewReader { proxy in
            let _ = BodyProbe.hit("SegmentsScroll", model)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if host.transcript != nil {
                        if host.showsTitleHeading {
                            Group {
                                if host.isRunning {
                                    RunHeadingSpace()
                                } else {
                                    TranscriptTitleHeading(gapBelow: speakers.count >= 2 ? DS.Layout.transcriptChipsGap : DS.Layout.transcriptTitleGap)
                                }
                            }
                            .padding(.horizontal, DS.Spacing.medium)
                            TranslationColumnLabels(pairColumn: layout.pairColumn, inset: DS.Spacing.medium)
                        }
                        let translations = host.transcript?.translation?.segments ?? [:]
                        let lastID = host.transcript?.segments.last?.id
                        let themeRevision = model.themeRevision
                        if speakers.count >= 2 {
                            SpeakerFilterRow(
                                speakers: speakers, unnamed: host.unnamedSpeakers, selection: speakerFilterBinding,
                                color: host.speakerColor(for:), themeRevision: themeRevision
                            )
                            .padding(.horizontal, DS.Spacing.medium)
                            .padding(.bottom, DS.Spacing.regular)
                        }
                        let chapters = derived.chapterOpenings.isEmpty ? [] : host.chapters
                        ForEach(derived.visible) { seg in
                            // One view per segment: optional siblings beside the card make the lazy stack walk every row's views as rows come and go.
                            VStack(alignment: .leading, spacing: 0) {
                                if let opened = derived.chapterOpenings[seg.id] {
                                    ForEach(opened.compactMap { id in chapters.first { $0.id == id } }) { chapter in
                                        ChapterHeading(host: host, chapter: chapter, inset: DS.Spacing.medium)
                                    }
                                }
                                SegmentCardSlot(
                                    host: host,
                                    segment: seg,
                                    hoveredSpeaker: $hoveredSpeaker,
                                    scrollHover: scrollHover,
                                    confidenceBucket: derived.confidenceByID[seg.id],
                                    qcIssues: qcByID[seg.id] ?? [],
                                    translation: translations[seg.id],
                                    translationSideBySide: model.settings.translationSideBySide,
                                    pairColumn: layout.pairColumn,
                                    isLast: seg.id == lastID,
                                    isSelected: selection.ids.contains(seg.id),
                                    isKeyFocused: showsFocusRing && focusedRow == seg.id,
                                    onPick: { pick(seg, $0) }
                                )
                                .id(seg.id)
                                .onScrollVisibilityChange(threshold: 0.5) { shown in
                                    if shown { visible.ids.insert(seg.id) } else { visible.ids.remove(seg.id) }
                                }
                                .opacity(opacity(for: seg))
                                .modifier(RunArrival(isFresh: host.isFresh(seg.id)))
                                .focusable()
                                .focused($focusedRow, equals: seg.id)
                                .focusEffectDisabled()
                                .onKeyPress(phases: .down) { handleKey($0, row: seg, proxy: proxy) }
                                if let gap = derived.pauseByPrev[seg.id] {
                                    LongPauseDivider(seconds: gap, themeRevision: themeRevision)
                                        .padding(.horizontal, DS.Spacing.medium)
                                }
                            }
                        }
                        RunTail(host: host)
                            .padding(.horizontal, DS.Spacing.medium)
                            .padding(.top, DS.Spacing.medium)
                    }
                }
                .frame(maxWidth: layout.width + 2 * DS.Spacing.medium, alignment: .leading)
                .padding(.horizontal, Self.margin)
                .padding(.top, host.showsTitleHeading ? 0 : DS.Spacing.regular)
                .padding(.bottom, DS.Spacing.large)
                .frame(maxWidth: .infinity)
            }
            .headerBandPage()
            .headerBandSource(isActive: !host.isRunning)
            .reportsTitleScroll(isActive: host.showsTitleHeading && !host.isRunning)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, _ in scrollHover.scrolled() }
            .onAppear { [rowsWindow] in scrollHover.pointer = { rowsWindow.view?.window?.mouseLocationOutsideOfEventStream } }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                readingWidth.measured($0, inset: 2 * Self.margin + 2 * DS.Spacing.medium, step: textStep, sideBySide: sideBySide)
            }
            .onChange(of: textStep) { _, _ in keepPlace(proxy: proxy) }
            .safeAreaInset(edge: .bottom) {
                if !selection.isEmpty, host.isEditable {
                    SegmentSelectionBar(ids: selection.ids) { selection.clear() }
                        .transition(.opacity)
                }
            }
            .onMoveCommand { moveFocus($0, proxy: proxy) }
            .scrollPosition($scrollPosition)
            .modifier(RunFollow(host: host, position: $scrollPosition, width: layout.width, inset: Self.margin + DS.Spacing.medium))
            .background {
                WindowAnchorView(anchor: rowsWindow).frame(width: 0, height: 0)
                PlaybackFollower(host: host, proxy: proxy, playhead: playhead, speakerFilter: speakerFilterBinding, pick: { ids in
                    selection.select(ids)
                    focusedRow = ids.first
                }) { id in
                    derived.visible.contains { $0.id == id }
                }
                if host.readingKey != nil {
                    SegmentReadingTarget(metrics: follow) { id in
                        derived.visible.first { $0.id == id }
                    }
                }
            }
            .readingFollow(metrics: follow, position: $scrollPosition, isEnabled: host.readingKey != nil) { target in
                withAnimation(DS.Motion.follow(reduceMotion: reduceMotion)) {
                    proxy.scrollTo(target.key, anchor: .center)
                }
            }
            .playheadFollow(metrics: playhead, position: $scrollPosition, host: host) { target in
                // A card not built yet is jumped to: an animated scroll there builds every card it passes on the way.
                proxy.scrollTo(target.key, anchor: .center)
            }
            .onChange(of: host.entryID) { _, _ in
                selection.clear()
                if host.startsAtTop { scrollPosition.scrollTo(edge: .top) }
            }
            .onChange(of: host.version) { _, _ in
                if !selection.isEmpty { selection.retain(Set(host.transcript?.segments.map(\.id) ?? [])) }
            }
            .onChange(of: speakerFilter) { _, newValue in
                if newValue != nil, host.find.isOpen { host.find.close() }
            }
            .onChange(of: host.speakers) { _, _ in dropGoneSpeakerFilter() }
            .onChange(of: host.unnamedSpeakers) { _, _ in dropGoneSpeakerFilter() }
            // Synchronous so a short transcript commits in the same pass the key changed in, not a frame later.
            .onChange(of: derivedKey, initial: true) { _, key in recomputeDerived(for: key) }
            .onChange(of: qcKey, initial: true) { _, key in recomputeQC(for: key) }
            .onChange(of: showsFocusRing ? focusedRow : nil) { _, id in host.playback.keyFocusedSegmentID = id }
            .onDisappear {
                if let derivedSource { host.rowsKeptForPaneSwitch?.keep(derived, for: derivedSource) }
                deriveTask?.cancel()
                qcTask?.cancel()
                host.playback.keyFocusedSegmentID = nil
                let top = derived.visible.firstIndex { visible.ids.contains($0.id) }
                host.playback.noteLayoutAnchor(
                    top.flatMap { $0 > 0 ? derived.visible[$0].id : nil }, in: host.entryID
                )
                host.playback.noteLayoutSelection(handedOverRows, in: host.entryID)
            }
        }
    }

    /// A new text size re-lays the rows out under the reader; the row under the playhead, or the first one in view, stays at the top.
    private func keepPlace(proxy: ScrollViewProxy) {
        let current = host.playback.currentSegmentID.flatMap { visible.ids.contains($0) ? $0 : nil }
        guard let place = current ?? derived.visible.first(where: { visible.ids.contains($0.id) })?.id else { return }
        Task { @MainActor in proxy.scrollTo(place, anchor: .top) }
    }

    /// What the other layout selects: the picked rows in list order, or the row the keys are on.
    private var handedOverRows: [TranscriptSegment.ID] {
        guard selection.isEmpty else { return derived.visible.map(\.id).filter(selection.ids.contains) }
        return showsFocusRing ? focusedRow.map { [$0] } ?? [] : []
    }

    private func pick(_ segment: TranscriptSegment, _ pick: SegmentPick) {
        focusedRow = segment.id
        showsFocusRing = false
        switch pick {
        case .plain: selection.clear()
        case .toggle: selection.toggle(segment.id)
        case .extend: selection.extend(to: segment.id, in: derived.visible.map(\.id))
        }
    }

    private func moveFocus(_ direction: MoveCommandDirection, proxy: ScrollViewProxy) {
        let offset: Int
        switch direction {
        case .up: offset = -1
        case .down: offset = 1
        default: return
        }
        let ids = derived.visible.map(\.id)
        guard !ids.isEmpty else { return }
        let next: Int
        if let focusedRow, let index = ids.firstIndex(of: focusedRow) {
            next = ids[min(max(index + offset, 0), ids.count - 1)]
        } else {
            next = offset > 0 ? ids[0] : ids[ids.count - 1]
        }
        showsFocusRing = true
        focusedRow = next
        proxy.scrollTo(next)
    }

    /// Return plays from the row, E edits it, and a number gives it (or the selection it belongs to) that speaker; 0 clears the speaker.
    private func handleKey(_ press: KeyPress, row: TranscriptSegment, proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !Self.editorHasKeys(in: rowsWindow.view?.window) else { return .ignored }
        // Taken here rather than left to onMoveCommand: clicked card text has the keys and would scroll a line with them.
        if press.modifiers.isDisjoint(with: [.shift, .control, .option, .command]), press.key == .upArrow || press.key == .downArrow {
            moveFocus(press.key == .upArrow ? .up : .down, proxy: proxy)
            return .handled
        }
        guard press.modifiers.isEmpty else { return .ignored }
        showsFocusRing = true
        if press.key == .return {
            host.playback.chooseSegment(id: row.id)
            return .handled
        }
        if press.key == .escape, !selection.isEmpty {
            selection.clear()
            return .handled
        }
        guard host.isEditable else { return .ignored }
        if press.characters == "e" {
            model.pendingSegmentEditID = row.id
            return .handled
        }
        if let digit = press.characters.first.flatMap(\.wholeNumberValue), press.characters.count == 1,
           let choice = SegmentSelection.speaker(forDigit: digit, in: host.speakers) {
            model.assignSpeaker(choice, toSegmentIDs: selection.targets(forRow: row.id))
            return .handled
        }
        return .ignored
    }

    /// A field or the segment editor has the keys; the read-only transcript text leaves them to the rows.
    private static func editorHasKeys(in window: NSWindow?) -> Bool {
        guard let text = window?.firstResponder as? NSText else { return false }
        return !(text is TranscriptNSTextView)
    }

    private var derivedKey: DerivedKey {
        DerivedKey(
            transcriptVersion: host.version,
            entryID: host.entryID,
            shownSpeakers: speakerFilter?.shownSpeakers(unnamed: host.unnamedSpeakers),
            favoritesOnly: host.favoritesOnly,
            // With the filter off the set cannot change the result, and carrying it would re-derive
            // the whole transcript on every star click.
            favorites: host.favoritesOnly ? host.favorites : [],
            chapters: ContinuousChunks.chapterStarts(host.chapters)
        )
    }

    private var qcKey: QCKey {
        QCKey(
            transcriptVersion: host.version,
            entryID: host.entryID,
            enabled: model.settings.showSubtitleQC,
            captionLength: model.settings.subtitleCaptionLength
        )
    }

    private func recomputeDerived(for key: DerivedKey) {
        deriveTask?.cancel()
        guard let segments = host.transcript?.segments else {
            derived = Derived()
            derivedSource = nil
            return
        }
        let shownSpeakers = key.shownSpeakers
        let favorites = key.favorites
        let favoritesOnly = key.favoritesOnly
        let chapters = key.chapters.map { Chapter(id: $0.id, title: "", start: $0.start) }
        let source = DerivedSource(
            entryID: key.entryID, segments: segments, shownSpeakers: shownSpeakers, favoritesOnly: favoritesOnly, favorites: favorites,
            chapters: key.chapters
        )
        if let kept = host.keptRows?.take(Derived.self, for: source) {
            derived = kept
            derivedSource = source
            return
        }
        guard segments.count > TranscriptDerive.synchronousCap else {
            derived = Self.derive(
                segments: segments, shownSpeakers: shownSpeakers, favorites: favorites, favoritesOnly: favoritesOnly, chapters: chapters
            )
            derivedSource = source
            return
        }
        deriveTask = Task {
            let computed = await Task.detached(priority: .userInitiated) {
                Self.derive(
                    segments: segments, shownSpeakers: shownSpeakers, favorites: favorites, favoritesOnly: favoritesOnly, chapters: chapters
                )
            }.value
            guard !Task.isCancelled else { return }
            derived = computed
            derivedSource = source
        }
    }

    private func recomputeQC(for key: QCKey) {
        qcTask?.cancel()
        guard key.enabled, let segments = host.transcript?.segments else {
            qcByID = [:]
            qcEntryID = nil
            return
        }
        let captionLength = key.captionLength
        let language = host.transcript?.language
        // Segment ids repeat across entries, so a kept-around map would badge the new entry's cards until the rebuild lands.
        if qcEntryID != key.entryID { qcByID = [:] }
        qcEntryID = key.entryID
        qcTask = Task {
            let work = Task.detached(priority: .userInitiated) {
                Self.subtitleQCIssues(segments: segments, captionLength: captionLength, language: language)
            }
            let computed = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            qcByID = computed
        }
    }

    nonisolated static func derive(
        segments: [TranscriptSegment], shownSpeakers: Set<String>?, favorites: Set<Int>, favoritesOnly: Bool, chapters: [Chapter] = []
    ) -> Derived {
        var pauseByPrev: [Int: Double] = [:]
        for pause in SegmentPauses.detect(segments: segments, thresholdSeconds: 3.0) {
            pauseByPrev[pause.afterSegmentID] = pause.durationSeconds
        }
        var confidenceByID: [Int: SegmentConfidence.Bucket] = [:]
        for segment in segments {
            if let value = SegmentConfidence.average(for: segment) {
                confidenceByID[segment.id] = SegmentConfidence.bucket(for: value)
            }
        }
        let visible = visibleSegments(from: segments, shownSpeakers: shownSpeakers, favorites: favorites, favoritesOnly: favoritesOnly)
        return Derived(
            pauseByPrev: pauseByPrev,
            confidenceByID: confidenceByID,
            visible: visible,
            chapterOpenings: ChapterPlacement.openings(chapters: chapters, segments: visible)
        )
    }

    nonisolated static func subtitleQCIssues(
        segments: [TranscriptSegment],
        captionLength: CaptionLength,
        language: String? = nil
    ) -> [Int: [SubtitleQC.Issue]] {
        SubtitleQC.issues(forSegments: segments, captionLength: captionLength, language: language)
    }

    nonisolated static func visibleSegments(
        from segments: [TranscriptSegment], shownSpeakers: Set<String>?, favorites: Set<Int>, favoritesOnly: Bool
    ) -> [TranscriptSegment] {
        segments.filter { segment in
            guard !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if let shownSpeakers {
                guard let speaker = segment.speaker, shownSpeakers.contains(speaker) else { return false }
            }
            guard !favoritesOnly || favorites.contains(segment.id) else { return false }
            return true
        }
    }

    /// The host already reads a filter whose speakers are gone as none; forgetting it keeps an undo from bringing it back.
    private func dropGoneSpeakerFilter() {
        if speakerFilter == nil { speakerFilterBinding.wrappedValue = nil }
    }

    private func opacity(for segment: TranscriptSegment) -> Double {
        guard let hoveredSpeaker else { return 1.0 }
        return segment.speaker == hoveredSpeaker ? 1.0 : 0.35
    }
}

/// Reads what one card draws from the window's state, so the scroll's own body doesn't and the card, which stays Equatable over those values, runs only when one of them moved.
struct SegmentCardSlot: View {
    let host: TranscriptHost
    let segment: TranscriptSegment
    let hoveredSpeaker: Binding<String?>
    var scrollHover = ScrollHover()
    let confidenceBucket: SegmentConfidence.Bucket?
    let qcIssues: [SubtitleQC.Issue]
    let translation: String?
    let translationSideBySide: Bool
    var pairColumn: CGFloat? = nil
    let isLast: Bool
    var isSelected = false
    var isKeyFocused = false
    var onPick: (SegmentPick) -> Void = { _ in }

    @Environment(AppModel.self) private var model

    var body: some View {
        BodyProbe.hit("SegmentCardSlot", model)
        let playback = host.playback
        let find = host.find
        let found = find.matches(in: segment.id)
        let speaker = SegmentCard.speakerLabel(for: segment.speaker) == nil ? nil : segment.speaker
        let part = host.readingKey == nil ? nil : model.readAloud.highlightSlot(forSegment: segment.id).part
        let reading = part?.entryID == host.readingKey ? part : nil
        return SegmentCard(
            segment: segment,
            isCurrent: playback.currentSegmentID == segment.id,
            hoveredSpeaker: hoveredSpeaker,
            scrollHover: scrollHover,
            confidenceBucket: confidenceBucket,
            qcIssues: qcIssues,
            translation: translation,
            translationSideBySide: translationSideBySide,
            pairColumn: translationSideBySide ? pairColumn : nil,
            reading: reading?.marks(sideBySide: translationSideBySide),
            isFavorite: host.favorites.contains(segment.id),
            note: host.note(for: segment.id),
            speakerColor: speaker.map { host.speakerColor(for: $0) },
            speakerHasPerson: speaker.map { host.hasPerson(forSpeaker: $0) } ?? false,
            matches: found,
            currentMatchID: found.isEmpty ? nil : find.currentMatch.flatMap { $0.segmentID == segment.id ? $0.id : nil },
            isHighlighting: find.isHighlighting,
            hasPlayer: playback.player != nil,
            isLast: isLast,
            entryID: host.entryID,
            monospacedTimestamps: model.settings.monospacedTimestamps,
            timestamps: model.settings.transcriptTimestamps,
            karaoke: model.settings.karaokeHighlight,
            themeRevision: model.themeRevision,
            isEditable: host.isEditable,
            pendingEdit: host.pendingEditSegmentID == segment.id,
            isSelected: isSelected,
            isKeyFocused: isKeyFocused,
            playback: playback,
            onEditAttempt: host.isEditable ? nil : { host.requestEditHint() },
            onPick: onPick,
            seeksOnDoubleClick: model.settings.seeksOnDoubleClick
        )
        .equatable()
        .background {
            if reading?.isPrimary == true { ReadingAnchorProbe(key: segment.id) }
            if playback.currentSegmentID == segment.id { PlayheadAnchorProbe(key: segment.id) }
        }
    }
}

/// The rows' own window, whose first responder the row keys check; an inactive app, as under test, has no key window.
@MainActor
private final class WindowAnchor {
    weak var view: NSView?
}

private struct WindowAnchorView: NSViewRepresentable {
    let anchor: WindowAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchor.view = view
    }
}

/// Tells the follow logic which card holds the sentence; a zero-size view so the highlight leaves the scroll's body alone.
private struct SegmentReadingTarget: View {
    let metrics: ReadingFollowMetrics
    let segment: (TranscriptSegment.ID) -> TranscriptSegment?

    @Environment(AppModel.self) private var model

    var body: some View {
        let primary = model.readingHighlights()?.spans.first
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: primary, initial: true) { _, primary in
                metrics.expect(primary.flatMap(target))
            }
    }

    private func target(for span: ReadingHighlight.Span) -> ReadingFollowMetrics.Target? {
        guard let segment = segment(span.segmentID) else { return nil }
        let text = span.inTranslation ? (model.transcript?.translation?.segments[span.segmentID] ?? "") : segment.text
        let length = Double((text as NSString).length)
        guard length > 0, span.range.length > 0 else { return ReadingFollowMetrics.Target(key: span.segmentID, span: 0...1) }
        let low = min(Double(span.range.location) / length, 1)
        let high = min(Double(span.range.location + span.range.length) / length, 1)
        return ReadingFollowMetrics.Target(key: span.segmentID, span: low...max(high, low))
    }
}

/// Tells the playhead's follow which segment is playing and scrolls to a search hit; a zero-size view so these reads leave the scroll's body alone.
private struct PlaybackFollower: View {
    let host: TranscriptHost
    let proxy: ScrollViewProxy
    let playhead: ReadingFollowMetrics
    let speakerFilter: Binding<SpeakerFilter?>
    let pick: ([TranscriptSegment.ID]) -> Void
    let isShown: (TranscriptSegment.ID) -> Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let playback = host.playback
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: playback.currentSegmentID) { _, id in segmentMoved(to: id) }
            .onChange(of: host.find.isOpen) { _, isOpen in
                if isOpen { speakerFilter.wrappedValue = nil }
            }
            .task(id: playback.pendingRevealSegmentID) { await revealPendingSegment() }
            .task {
                playhead.expect(playback.currentSegmentID.map { ReadingFollowMetrics.Target(key: $0, span: 0...1) })
                await landOnCurrentSegment()
            }
    }

    private func segmentMoved(to id: TranscriptSegment.ID?) {
        guard let id else {
            playhead.expect(nil)
            return
        }
        let scroll = host.playback.selectionScroll(for: id, findIsOpen: host.find.isOpen)
        playhead.followNext = scroll == .follow
        playhead.expect(ReadingFollowMetrics.Target(key: id, span: 0...1))
        guard scroll == .reveal else { return }
        host.readingScrolledByUser()
        withAnimation(DS.Motion.follow(reduceMotion: reduceMotion)) {
            proxy.scrollTo(id, anchor: .center)
        }
    }

    /// A layout switch picks the rows whose text the other layout had selected, else brings you to its playing or its top segment.
    private func landOnCurrentSegment() async {
        let playback = host.playback
        guard playback.pendingRevealSegmentID == nil else { return }
        await Task.yield()
        guard !Task.isCancelled else { return }
        let picked = playback.takeLayoutSelection(in: host.entryID)
        if let first = picked.first, await PendingReveal.waitUntil({ isShown(first) }) {
            pick(picked.filter(isShown))
            proxy.scrollTo(first, anchor: .center)
            return
        }
        guard let id = playback.currentSegmentID else {
            guard let top = playback.takeLayoutAnchor(in: host.entryID),
                  await PendingReveal.waitUntil({ isShown(top) }) else { return }
            proxy.scrollTo(top, anchor: .top)
            return
        }
        guard await PendingReveal.waitUntil({ isShown(id) }) else { return }
        proxy.scrollTo(id, anchor: .center)
    }

    /// A search result writes its segment before this view is built, so the jump is read here rather
    /// than watched on `currentSegmentID`; the row it names exists only once the derive lands, which
    /// is a detached hop for a long transcript.
    private func revealPendingSegment() async {
        guard let id = host.playback.pendingRevealSegmentID else { return }
        guard await PendingReveal.waitUntil({ isShown(id) }) else { return }
        host.readingScrolledByUser()
        withAnimation(DS.Motion.follow(reduceMotion: reduceMotion)) {
            proxy.scrollTo(id, anchor: .center)
        }
    }
}
