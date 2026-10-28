import SwiftUI
import ParolaCore

struct SegmentsScroll: View {
    struct Derived {
        var pauseByPrev: [Int: Double] = [:]
        var confidenceByID: [Int: SegmentConfidence.Bucket] = [:]
        var visible: [TranscriptSegment] = []
    }

    private struct DerivedKey: Equatable {
        let transcriptVersion: Int
        let entryID: LibraryEntry.ID?
        let speakerFilter: String?
        let favoritesOnly: Bool
        let favorites: Set<Int>
    }

    private struct QCKey: Equatable {
        let transcriptVersion: Int
        let entryID: LibraryEntry.ID?
        let enabled: Bool
        let captionLength: CaptionLength
    }

    let host: TranscriptHost

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.transcriptTextStep) private var textStep
    @State private var hoveredSpeaker: String?
    @State private var derived = Derived()
    @State private var qcByID: [Int: [SubtitleQC.Issue]] = [:]
    @State private var deriveTask: Task<Void, Never>?
    @State private var qcTask: Task<Void, Never>?
    @State private var qcEntryID: LibraryEntry.ID?
    @State private var scrollPosition = ScrollPosition()
    @State private var follow = ReadingFollowMetrics()

    private var speakerFilterBinding: Binding<String?> {
        Binding(get: { host.speakerFilter }, set: { host.speakerFilter = $0 })
    }

    private var speakerFilter: String? {
        host.speakerFilter
    }

    var body: some View {
        ScrollViewReader { proxy in
            let _ = BodyProbe.hit("SegmentsScroll", model)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DS.Spacing.small) {
                    if host.transcript != nil {
                        if host.showsTitleHeading { TranscriptTitleHeading() }
                        let speakers = host.speakers
                        let translations = host.transcript?.translation?.segments ?? [:]
                        let lastID = host.transcript?.segments.last?.id
                        let themeRevision = model.themeRevision
                        if speakers.count >= 2 {
                            SpeakerFilterRow(
                                speakers: speakers, selection: speakerFilterBinding,
                                color: host.speakerColor(for:), themeRevision: themeRevision
                            )
                            .padding(.bottom, DS.Spacing.tight)
                        }
                        ForEach(derived.visible) { seg in
                            SegmentCardSlot(
                                host: host,
                                segment: seg,
                                hoveredSpeaker: $hoveredSpeaker,
                                confidenceBucket: derived.confidenceByID[seg.id],
                                qcIssues: qcByID[seg.id] ?? [],
                                translation: translations[seg.id],
                                translationSideBySide: model.translationSideBySide,
                                isLast: seg.id == lastID
                            )
                            .id(seg.id)
                            .opacity(opacity(for: seg))
                            if let gap = derived.pauseByPrev[seg.id] {
                                LongPauseDivider(seconds: gap, themeRevision: themeRevision)
                            }
                        }
                    }
                }
                .frame(maxWidth: DS.Layout.readingColumn(textStep), alignment: .leading)
                .padding(.horizontal, DS.Spacing.large)
                .padding(.top, host.showsTitleHeading ? 0 : DS.Spacing.regular)
                .padding(.bottom, DS.Spacing.regular)
                .frame(maxWidth: .infinity)
            }
            .scrollPosition($scrollPosition)
            .background {
                PlaybackFollower(host: host, proxy: proxy, speakerFilter: speakerFilterBinding) { id in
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
            .onChange(of: speakerFilter) { _, newValue in
                if newValue != nil, host.find.isOpen { host.find.close() }
            }
            .onChange(of: host.speakers) { _, speakers in
                if let current = speakerFilter, !speakers.contains(current) {
                    speakerFilterBinding.wrappedValue = nil
                }
            }
            // Synchronous so a short transcript commits in the same pass the key changed in, not a frame later.
            .onChange(of: derivedKey, initial: true) { _, key in recomputeDerived(for: key) }
            .onChange(of: qcKey, initial: true) { _, key in recomputeQC(for: key) }
            .onDisappear {
                deriveTask?.cancel()
                qcTask?.cancel()
            }
        }
    }

    private var derivedKey: DerivedKey {
        DerivedKey(
            transcriptVersion: host.version,
            entryID: host.entryID,
            speakerFilter: speakerFilter,
            favoritesOnly: host.favoritesOnly,
            // With the filter off the set cannot change the result, and carrying it would re-derive
            // the whole transcript on every star click.
            favorites: host.favoritesOnly ? host.favorites : []
        )
    }

    private var qcKey: QCKey {
        QCKey(
            transcriptVersion: host.version,
            entryID: host.entryID,
            enabled: model.showSubtitleQC,
            captionLength: model.subtitleCaptionLength
        )
    }

    private func recomputeDerived(for key: DerivedKey) {
        deriveTask?.cancel()
        guard let segments = host.transcript?.segments else {
            derived = Derived()
            return
        }
        let speakerFilter = key.speakerFilter
        let favorites = key.favorites
        let favoritesOnly = key.favoritesOnly
        guard segments.count > TranscriptDerive.synchronousCap else {
            derived = Self.derive(segments: segments, speakerFilter: speakerFilter, favorites: favorites, favoritesOnly: favoritesOnly)
            return
        }
        deriveTask = Task {
            let computed = await Task.detached(priority: .userInitiated) {
                Self.derive(segments: segments, speakerFilter: speakerFilter, favorites: favorites, favoritesOnly: favoritesOnly)
            }.value
            guard !Task.isCancelled else { return }
            derived = computed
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
        segments: [TranscriptSegment], speakerFilter: String?, favorites: Set<Int>, favoritesOnly: Bool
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
        return Derived(
            pauseByPrev: pauseByPrev,
            confidenceByID: confidenceByID,
            visible: visibleSegments(from: segments, speakerFilter: speakerFilter, favorites: favorites, favoritesOnly: favoritesOnly)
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
        from segments: [TranscriptSegment], speakerFilter: String?, favorites: Set<Int>, favoritesOnly: Bool
    ) -> [TranscriptSegment] {
        segments.filter { segment in
            guard !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if let speakerFilter, segment.speaker != speakerFilter { return false }
            guard !favoritesOnly || favorites.contains(segment.id) else { return false }
            return true
        }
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
    let confidenceBucket: SegmentConfidence.Bucket?
    let qcIssues: [SubtitleQC.Issue]
    let translation: String?
    let translationSideBySide: Bool
    let isLast: Bool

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
            confidenceBucket: confidenceBucket,
            qcIssues: qcIssues,
            translation: translation,
            translationSideBySide: translationSideBySide,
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
            monospacedTimestamps: model.monospacedTimestamps,
            karaoke: model.karaokeHighlight,
            themeRevision: model.themeRevision,
            isEditable: host.isEditable,
            pendingEdit: host.pendingEditSegmentID == segment.id,
            playback: playback,
            onEditAttempt: host.isEditable ? nil : { host.requestEditHint() }
        )
        .equatable()
        .background {
            if reading?.isPrimary == true { ReadingAnchorProbe(key: segment.id) }
        }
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

/// Scrolls to the playing segment and to a search hit; a zero-size view so these reads leave the scroll's body alone.
private struct PlaybackFollower: View {
    let host: TranscriptHost
    let proxy: ScrollViewProxy
    let speakerFilter: Binding<String?>
    let isShown: (TranscriptSegment.ID) -> Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let playback = host.playback
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: playback.currentSegmentID) { _, id in
                guard let id, playback.followsSelection(id, findIsOpen: host.find.isOpen) else { return }
                host.readingScrolledByUser()
                withAnimation(DS.Motion.follow(reduceMotion: reduceMotion)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            .onChange(of: host.find.isOpen) { _, isOpen in
                if isOpen { speakerFilter.wrappedValue = nil }
            }
            .task(id: playback.pendingRevealSegmentID) { await revealPendingSegment() }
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
