import SwiftUI
import ParolaCore

struct ContinuousTranscriptView: View {
    let host: TranscriptHost

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.transcriptTextStep) private var textStep
    @State private var scrollPosition = ScrollPosition()
    @State private var follow = ReadingFollowMetrics()
    @State private var playhead = ReadingFollowMetrics()
    @State private var readingWidth = ReadingWidth()
    @State private var visible = VisibleTargets()

    var body: some View {
        let sideBySide = model.settings.translationSideBySide && host.transcript?.translation != nil
        let layout = readingWidth.layout(step: textStep, sideBySide: sideBySide)
        ScrollViewReader { proxy in
            ScrollView {
                ContinuousChunks(host: host, scrollProxy: proxy, pairColumn: layout.pairColumn, visible: visible)
                    .frame(maxWidth: layout.width, alignment: .leading)
                    .padding(.horizontal, DS.Spacing.large)
                    .padding(.top, host.showsTitleHeading ? 0 : DS.Spacing.large)
                    .padding(.bottom, DS.Spacing.large)
                    .frame(maxWidth: .infinity)
            }
            .headerBandPage()
            .headerBandSource(isActive: !host.isRunning)
            .reportsTitleScroll(isActive: host.showsTitleHeading && !host.isRunning)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                readingWidth.measured($0, inset: 2 * DS.Spacing.large, step: textStep, sideBySide: sideBySide)
            }
            .scrollPosition($scrollPosition)
            .modifier(RunFollow(host: host, position: $scrollPosition, width: layout.width, inset: DS.Spacing.large))
            .onChange(of: host.entryID) { _, _ in
                if host.startsAtTop { scrollPosition.scrollTo(edge: .top) }
            }
            .readingFollow(metrics: follow, position: $scrollPosition, isEnabled: host.readingKey != nil) { target in
                withAnimation(DS.Motion.follow(reduceMotion: reduceMotion)) {
                    proxy.scrollTo(target.key, anchor: .top)
                }
            }
            .playheadFollow(metrics: playhead, position: $scrollPosition, host: host) { target in
                withAnimation(DS.Motion.follow(reduceMotion: reduceMotion)) {
                    proxy.scrollTo(target.key, anchor: .center)
                }
            }
        }
    }
}

struct ContinuousChunks: View {
    struct SegmentRun {
        let offsets: Range<Int>
        let baseColor: Color?
        let rawText: String
    }

    struct Chunk: Identifiable {
        let id: Int
        var text: AttributedString
        var translation: AttributedString?
        let runs: [TranscriptSegment.ID: SegmentRun]
        /// Where each segment's translation sits in `translation`, for the reading highlight.
        var translationRuns: [TranscriptSegment.ID: SegmentRun] = [:]
        /// The speaker this run belongs to, so the chunk can offer to assign it.
        var speaker: String?
        /// Who opens this turn, and when; nil for the rest of a turn the chunk caps split.
        var heading: Heading?
        /// The chapters whose headings sit above this chunk.
        var chapterIDs: [Chapter.ID] = []

        var firstSegmentID: TranscriptSegment.ID? {
            runs.min { $0.value.offsets.lowerBound < $1.value.offsets.lowerBound }?.key
        }
    }

    struct Heading: Equatable {
        let label: String?
        let start: Double
    }

    /// Holds the signature of the chunks currently on screen. A build that never lands must not claim one.
    struct BuildGate {
        private(set) var appliedSignature: Int?

        func needsRebuild(for signature: Int) -> Bool {
            signature != appliedSignature
        }

        mutating func applied(_ signature: Int) {
            appliedSignature = signature
        }

        mutating func reset() {
            appliedSignature = nil
        }
    }

    nonisolated static let softSegmentCap = TranscriptParagraphBuilder.softSegmentCap
    nonisolated static let hardSegmentCap = TranscriptParagraphBuilder.hardSegmentCap

    struct PaintedReading: Equatable {
        let chunk: Int
        let offsets: Range<Int>
        let inTranslation: Bool
    }

    /// What the chunks on screen were built from, so chunks kept across a pane switch come back only for the same text.
    private struct ChunksSource: Equatable {
        let entryID: LibraryEntry.ID?
        let signature: Int
        let themeRevision: Int
    }

    private struct KeptChunks {
        let chunks: [Chunk]
        let chunkIndexBySegment: [TranscriptSegment.ID: Int]
        let highlightedSegmentID: TranscriptSegment.ID?
        let nowChunkID: Chunk.ID?
        let paintedReading: [PaintedReading]
    }

    let host: TranscriptHost
    let scrollProxy: ScrollViewProxy
    /// The width of each column when a translation sits beside its original; nil stacks the pair.
    var pairColumn: CGFloat?
    let visible: VisibleTargets

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.transcriptTextStep) private var textStep
    @Environment(ReadingFollowMetrics.self) private var follow: ReadingFollowMetrics?
    @Environment(\.playheadMetrics) private var playhead
    @State private var paintedReading: [PaintedReading] = []
    @State private var readingChunkID: Chunk.ID?
    @State private var readingInTranslation = false
    @State private var chunks: [Chunk] = []
    @State private var chunkIndexBySegment: [TranscriptSegment.ID: Int] = [:]
    @State private var highlightedSegmentID: TranscriptSegment.ID?
    @State private var nowChunkID: Chunk.ID?
    @State private var hasLanded = false
    @State private var revealAwaitingChunk: TranscriptSegment.ID?
    @State private var gate = BuildGate()
    @State private var builtFrom: ChunksSource?
    @State private var buildTask: Task<Void, Never>?
    @State private var assigningChunkID: Chunk.ID?
    @State private var handedSelection: (chunkID: Chunk.ID, selection: TranscriptTextSelection)?
    @State private var landing: Task<Void, Never>?
    @State private var renamingSpeaker: String?
    @State private var draftSpeakerName: String = ""

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if host.showsTitleHeading {
                if host.isRunning { RunHeadingSpace() } else { TranscriptTitleHeading() }
                TranslationColumnLabels(pairColumn: pairColumn)
            }
            ForEach(chunks) { chunk in
                chunkRow(chunk)
                    .modifier(RunArrival(isFresh: chunk.firstSegmentID.map(host.isFresh) ?? false))
                    .id(chunk.id)
            }
            RunTail(host: host)
        }
        .overlayPreferenceValue(NowBarKey.self) { anchor in
            NowBar(anchor: anchor)
        }
        .onAppear { rebuildChunks() }
        .onDisappear {
            landing?.cancel()
            if let builtFrom {
                host.rowsKeptForPaneSwitch?.keep(
                    KeptChunks(
                        chunks: chunks, chunkIndexBySegment: chunkIndexBySegment, highlightedSegmentID: highlightedSegmentID,
                        nowChunkID: nowChunkID, paintedReading: paintedReading
                    ),
                    for: builtFrom
                )
            }
            let top = chunks.first { visible.ids.contains($0.id) }
            host.playback.noteLayoutAnchor(top.flatMap { $0.id > 0 ? $0.firstSegmentID : nil }, in: host.entryID)
        }
        .onChange(of: host.version) { _, _ in rebuildChunks() }
        .onChange(of: chunkIndexBySegment) { _, _ in
            scrollToPendingReveal()
            playhead?.expect(host.playback.currentSegmentID.flatMap(playheadTarget))
        }
        .onChange(of: host.favoritesOnly) { _, _ in rebuildChunks() }
        .onChange(of: host.favorites) { _, _ in rebuildChunks() }
        .onChange(of: Self.chapterStarts(host.chapters)) { _, _ in rebuildChunks() }
        // The chunks cache resolved colours, so a theme change has to rebuild them.
        .onChange(of: model.themeRevision) { _, _ in rebuildChunks(force: true) }
        .onChange(of: textStep) { _, _ in keepPlace() }
        .onChange(of: contrast) { _, _ in applyReadingHighlight() }
        .onChange(of: model.settings.translationSideBySide) { _, _ in applyReadingHighlight() }
        .background {
            ChunkFollower(
                host: host,
                moveHighlight: {
                    applyHighlight()
                    playheadMoved()
                },
                moveReading: { applyReadingHighlight() },
                reveal: { await revealPendingSegment() }
            )
        }
        .onTranscriptReplaced {
            renamingSpeaker = nil
            assigningChunkID = nil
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

    /// What decides where headings sit; a renamed chapter keeps its place and its chunk.
    static func chapterStarts(_ chapters: [Chapter]) -> [ChapterStart] {
        chapters.map { ChapterStart(id: $0.id, start: $0.start) }
    }

    struct ChapterStart: Equatable {
        let id: Chapter.ID
        let start: Double
    }

    private var isRenamingSpeaker: Binding<Bool> {
        Binding(get: { renamingSpeaker != nil }, set: { if !$0 { renamingSpeaker = nil } })
    }

    private func assigningBinding(for chunk: Chunk) -> Binding<Bool> {
        Binding(
            get: { assigningChunkID == chunk.id },
            set: { assigningChunkID = $0 ? chunk.id : nil }
        )
    }

    @ViewBuilder
    private func chunkRow(_ chunk: Chunk) -> some View {
        let find = host.find
        let text = find.matches.isEmpty
            ? chunk.text
            : Self.searched(chunk, matches: find.matches(in:), currentMatchID: find.currentMatch?.id)
        let probeOriginal = readingChunkID == chunk.id && !readingInTranslation
        let probeTranslation = readingChunkID == chunk.id && readingInTranslation
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            ForEach(chapters(of: chunk)) { chapter in
                ChapterHeading(host: host, chapter: chapter)
            }
            if let heading = chunk.heading, TurnHeader.isShown(heading, timestamps: model.settings.transcriptTimestamps) {
                TurnHeader(
                    host: host,
                    heading: heading,
                    speaker: chunk.speaker,
                    firstSegmentID: chunk.firstSegmentID,
                    copyText: { Self.turnText(at: chunk.id, in: chunks) },
                    isAssigning: assigningBinding(for: chunk),
                    onRenameLabel: { label in
                        draftSpeakerName = label
                        renamingSpeaker = label
                    }
                )
            }
            Group {
                if let translation = chunk.translation, let pairColumn {
                    HStack(alignment: .top, spacing: DS.Layout.readingPairGutter) {
                        chunkText(text, chunk: chunk, probe: probeOriginal ? chunk.id : nil)
                            .frame(width: pairColumn, alignment: .leading)
                        chunkText(translation, chunk: chunk, probe: probeTranslation ? chunk.id : nil, translated: true)
                            .frame(width: pairColumn, alignment: .leading)
                    }
                    .overlay { PairDivider() }
                } else {
                    VStack(alignment: .leading, spacing: DS.Spacing.snug) {
                        chunkText(text, chunk: chunk, probe: probeOriginal ? chunk.id : nil)
                        if let translation = chunk.translation {
                            chunkText(translation, chunk: chunk, probe: probeTranslation ? chunk.id : nil, translated: true)
                                .padding(.leading, DS.Spacing.regular)
                                .overlay(alignment: .leading) {
                                    Rectangle().fill(DS.Palette.divider).frame(width: 2)
                                }
                        }
                    }
                }
            }
        }
        .padding(.top, chunk.id == 0 ? 0 : (chunk.heading == nil ? DS.Spacing.regular : DS.Layout.turnGap))
        .anchorPreference(key: NowBarKey.self, value: .bounds) { chunk.id == nowChunkID ? $0 : nil }
        .background {
            if chunk.id == nowChunkID { PlayheadAnchorProbe(key: chunk.id) }
        }
        .onScrollVisibilityChange(threshold: 0.5) { shown in
            if shown { visible.ids.insert(chunk.id) } else { visible.ids.remove(chunk.id) }
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded { host.requestEditHint() }, including: host.isEditable ? .subviews : .all)
    }

    private func chapters(of chunk: Chunk) -> [Chapter] {
        guard !chunk.chapterIDs.isEmpty else { return [] }
        let chapters = host.chapters
        return chunk.chapterIDs.compactMap { id in chapters.first { $0.id == id } }
    }

    private func chunkText(_ text: AttributedString, chunk: Chunk, probe: Int? = nil, translated: Bool = false) -> some View {
        TranscriptTextView(
            text: text,
            leaf: "Chunk.Text",
            handlers: TranscriptTextHandlers(
                menu: { context in paragraphMenu(chunk, context, translated: translated).groups },
                onClick: { url, _ in
                    guard let id = Self.seekSegmentID(url) else { return }
                    host.playback.chooseSegment(id: id)
                },
                onDoubleClick: { host.requestEditHint() },
                seeksOnDoubleClick: model.settings.seeksOnDoubleClick,
                copying: .hiding(of: { [host] in host.transcript }, from: model)
            ),
            selection: !translated && handedSelection?.chunkID == chunk.id ? handedSelection?.selection : nil
        )
        // Definite height; without it the inspector's constraint pass re-measures the chunk text in a loop (main-thread freeze on long audio).
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if let probe { ReadingAnchorProbe(key: probe) }
        }
    }

    /// What Copy Turn puts on the pasteboard: the name on its own line, then the turn's words.
    static func turnText(_ chunk: Chunk) -> String {
        let body = String(chunk.text.characters)
        guard let label = chunk.heading?.label else { return body }
        return label + "\n" + body
    }

    /// The whole turn a chunk belongs to, the chunks the caps split off it included, as spoken or as translated.
    static func turnText(at index: Int, in chunks: [Chunk], translated: Bool = false) -> String {
        guard chunks.indices.contains(index) else { return "" }
        let start = chunks[...index].lastIndex { $0.heading != nil } ?? 0
        let end = chunks[(index + 1)...].firstIndex { $0.heading != nil } ?? chunks.endIndex
        let turn = chunks[start..<max(end, start + 1)]
        guard translated else {
            return ([turnText(chunks[start])] + turn.dropFirst().map { String($0.text.characters) }).joined(separator: "\n\n")
        }
        let body = turn.compactMap { $0.translation.map { String($0.characters) } }.joined(separator: "\n\n")
        return chunks[start].heading?.label.map { $0 + "\n" + body } ?? body
    }

    nonisolated static func seekSegmentID(_ url: URL?) -> TranscriptSegment.ID? {
        guard let url, url.scheme == "parola-seek" else { return nil }
        return url.host.flatMap(Int.init)
    }

    private func paragraphMenu(_ chunk: Chunk, _ context: TranscriptTextMenuContext, translated: Bool) -> ParagraphMenu {
        let id = Self.seekSegmentID(context.link) ?? chunk.firstSegmentID
        return ParagraphMenu(
            segment: id.flatMap { id in host.transcript?.segments.first { $0.id == id } },
            context: context,
            turnText: Self.turnText(at: chunk.id, in: chunks, translated: translated),
            isOneVoice: host.speakers.count < 2,
            host: host,
            model: model
        )
    }

    /// A search result writes its segment before this view is built, so the jump is read here rather
    /// than watched on `currentSegmentID`; the chunk holding it exists only once the build lands.
    private func revealPendingSegment() async {
        guard let id = host.playback.pendingRevealSegmentID else { return }
        // The scroll on the chunk change lands before the new rows are laid out and can miss; this one follows it.
        revealAwaitingChunk = id
        defer { if revealAwaitingChunk == id { revealAwaitingChunk = nil } }
        _ = await PendingReveal.waitUntil { chunkIndexBySegment[id] != nil }
        guard revealAwaitingChunk == id, let chunkID = chunkIndexBySegment[id] else { return }
        host.readingScrolledByUser()
        withAnimation(DS.Motion.follow(reduceMotion: reduceMotion)) {
            scrollProxy.scrollTo(chunkID, anchor: .center)
        }
    }

    private func scrollToPendingReveal() {
        guard let id = revealAwaitingChunk, let chunkID = chunkIndexBySegment[id] else { return }
        host.readingScrolledByUser()
        scrollProxy.scrollTo(chunkID, anchor: .center)
    }

    static let synchronousBuildCap = 200

    private func rebuildChunks(force: Bool = false) {
        guard let transcript = host.transcript else {
            buildTask?.cancel()
            gate.reset()
            builtFrom = nil
            nowChunkID = nil
            chunks = []
            chunkIndexBySegment = [:]
            highlightedSegmentID = nil
            paintedReading = []
            readingChunkID = nil
            follow?.expect(nil)
            return
        }
        let showsNames = host.speakers.count >= 2
        let favoritesOnly = host.favoritesOnly
        let favorites = host.favorites
        let segments = favoritesOnly ? transcript.segments.filter { favorites.contains($0.id) } : transcript.segments
        let translations = transcript.translation?.segments ?? [:]
        let openings = ChapterPlacement.openings(chapters: host.chapters, segments: segments)
        // transcriptVersion also bumps for mutations that can't change the rendered text
        // (duration backfill, playback bookkeeping); skip the expensive rebuild for those.
        let signature = Self.contentSignature(
            segments: segments, useSpeakerColor: showsNames, favoritesOnly: favoritesOnly,
            favorites: favorites, translations: translations, chapterOpenings: openings
        )
        let source = ChunksSource(entryID: host.entryID, signature: signature, themeRevision: model.themeRevision)
        if !force, let kept = host.keptRows?.take(KeptChunks.self, for: source) {
            restore(kept, from: source)
            return
        }
        guard force || gate.needsRebuild(for: signature) else { return }
        buildTask?.cancel()
        // DS's resolved palette is main-actor storage; read it here so the detached build never touches it.
        let primaryText = DS.Color.primaryText
        let accent = DS.Color.accentInk
        let secondaryText = DS.Color.secondaryText
        if segments.count <= Self.synchronousBuildCap {
            apply(
                Self.build(
                    segments: segments, useSpeakerColor: showsNames, primaryText: primaryText,
                    favoriteColor: accent, favorites: favorites, translations: translations,
                    translationColor: secondaryText, chapterOpenings: openings
                ),
                source: source
            )
        } else {
            buildTask = Task {
                await Self.buildOffMain(
                    segments: segments,
                    useSpeakerColor: showsNames,
                    primaryText: primaryText,
                    favoriteColor: accent,
                    favorites: favorites,
                    translations: translations,
                    translationColor: secondaryText,
                    chapterOpenings: openings,
                    signature: signature,
                    apply: { built, _ in apply(built, source: source) }
                )
            }
        }
    }

    /// The gate records the signature only once the chunks land, so a build the next pass cancels leaves work to do.
    static func buildOffMain(
        segments: [TranscriptSegment],
        useSpeakerColor: Bool,
        primaryText: Color,
        favoriteColor: Color,
        favorites: Set<Int>,
        translations: [Int: String],
        translationColor: Color,
        chapterOpenings: [TranscriptSegment.ID: [Chapter.ID]] = [:],
        signature: Int,
        apply: ([Chunk], Int) -> Void
    ) async {
        let built = await Task.detached(priority: .userInitiated) {
            build(
                segments: segments, useSpeakerColor: useSpeakerColor, primaryText: primaryText,
                favoriteColor: favoriteColor, favorites: favorites, translations: translations,
                translationColor: translationColor, chapterOpenings: chapterOpenings
            )
        }.value
        guard !Task.isCancelled else { return }
        apply(built, signature)
    }

    private func apply(_ built: [Chunk], source: ChunksSource) {
        chunks = built
        chunkIndexBySegment = Self.chunkIndexBySegment(for: built)
        highlightedSegmentID = nil
        paintedReading = []
        gate.applied(source.signature)
        builtFrom = source
        applyHighlight()
        applyReadingHighlight()
        landOnCurrentSegment()
    }

    /// The highlights come back as they were painted, then move to where the playhead and the reading are now.
    private func restore(_ kept: KeptChunks, from source: ChunksSource) {
        buildTask?.cancel()
        chunks = kept.chunks
        chunkIndexBySegment = kept.chunkIndexBySegment
        highlightedSegmentID = kept.highlightedSegmentID
        nowChunkID = kept.nowChunkID
        paintedReading = kept.paintedReading
        gate.applied(source.signature)
        builtFrom = source
        applyHighlight()
        applyReadingHighlight()
        landOnCurrentSegment()
    }

    /// A layout switch selects the text of the rows the other layout had picked, else brings you to its playing or its top segment.
    private func landOnCurrentSegment() {
        guard !hasLanded else { return }
        hasLanded = true
        guard host.playback.pendingRevealSegmentID == nil else { return }
        landing = Task { @MainActor in
            guard !Task.isCancelled else { return }
            let picked = host.playback.takeLayoutSelection(in: host.entryID)
            let top = host.playback.takeLayoutAnchor(in: host.entryID)
            if let handed = Self.textSelection(of: picked, in: chunks, chunkIndexBySegment: chunkIndexBySegment) {
                handedSelection = (chunks[handed.chunk].id, TranscriptTextSelection(range: handed.range))
                scrollProxy.scrollTo(handed.chunk, anchor: .center)
            } else if let id = host.playback.currentSegmentID {
                guard let chunk = chunkIndexBySegment[id] else { return }
                scrollProxy.scrollTo(chunk, anchor: .center)
            } else if let top, let chunk = chunkIndexBySegment[top] {
                scrollProxy.scrollTo(chunk, anchor: .top)
            }
        }
    }

    /// The text of the picked segments in the paragraph holding the first one, from the first to the last of them there.
    static func textSelection(
        of segmentIDs: [TranscriptSegment.ID], in chunks: [Chunk], chunkIndexBySegment: [TranscriptSegment.ID: Int]
    ) -> (chunk: Int, range: NSRange)? {
        guard let first = segmentIDs.first, let index = chunkIndexBySegment[first], chunks.indices.contains(index) else { return nil }
        let runs = segmentIDs.compactMap { chunks[index].runs[$0]?.offsets }
        guard var lower = runs.map(\.lowerBound).min(), var upper = runs.map(\.upperBound).max() else { return nil }
        let text = String(chunks[index].text.characters)
        let characters = Array(text)
        guard upper <= characters.count else { return nil }
        while lower < upper, characters[lower].isWhitespace { lower += 1 }
        while upper > lower, characters[upper - 1].isWhitespace { upper -= 1 }
        guard lower < upper else { return nil }
        let start = text.index(text.startIndex, offsetBy: lower)
        let end = text.index(text.startIndex, offsetBy: upper)
        return (index, NSRange(start..<end, in: text))
    }

    /// A new text size re-lays the text out under the reader; the turn under the playhead, or the first one in view, stays at the top.
    private func keepPlace() {
        let current = host.playback.currentSegmentID.flatMap { chunkIndexBySegment[$0] }
        let place = current.flatMap { visible.ids.contains($0) ? $0 : nil }
            ?? chunks.first { visible.ids.contains($0.id) }?.id
        guard let place else { return }
        Task { @MainActor in scrollProxy.scrollTo(place, anchor: .top) }
    }

    private func applyReadingHighlight() {
        var updated = chunks
        for painted in paintedReading where updated.indices.contains(painted.chunk) {
            if painted.inTranslation {
                guard var text = updated[painted.chunk].translation else { continue }
                ReadingHighlightStyle.paint(&text, offsets: painted.offsets, wash: nil)
                updated[painted.chunk].translation = text
            } else {
                ReadingHighlightStyle.paint(&updated[painted.chunk].text, offsets: painted.offsets, wash: nil)
            }
        }
        let placement = host.readingKey == nil
            ? ReadingPlacement()
            : Self.readingPlacement(
                for: model.readingHighlights(), in: updated, chunkIndexBySegment: chunkIndexBySegment,
                sideBySide: model.settings.translationSideBySide
            )
        let wash = ReadingHighlightStyle.wash(increasedContrast: contrast == .increased)
        for painted in placement.painted {
            if painted.inTranslation {
                guard var text = updated[painted.chunk].translation else { continue }
                ReadingHighlightStyle.paint(&text, offsets: painted.offsets, wash: wash)
                updated[painted.chunk].translation = text
            } else {
                ReadingHighlightStyle.paint(&updated[painted.chunk].text, offsets: painted.offsets, wash: wash)
            }
        }
        if !paintedReading.isEmpty || !placement.painted.isEmpty { chunks = updated }
        paintedReading = placement.painted
        readingChunkID = placement.target?.key
        readingInTranslation = placement.targetInTranslation
        follow?.expect(placement.target)
    }

    struct ReadingPlacement: Equatable {
        var painted: [PaintedReading] = []
        var target: ReadingFollowMetrics.Target?
        var targetInTranslation = false
    }

    /// Which character spans of which chunks carry the wash, and where the first one sits in its chunk.
    static func readingPlacement(
        for highlight: ReadingHighlight?,
        in chunks: [Chunk],
        chunkIndexBySegment: [TranscriptSegment.ID: Int],
        sideBySide: Bool
    ) -> ReadingPlacement {
        guard let highlight else { return ReadingPlacement() }
        var placement = ReadingPlacement()
        var seen = Set<TranscriptSegment.ID>()
        for segmentID in highlight.spans.map(\.segmentID) where seen.insert(segmentID).inserted {
            guard let index = chunkIndexBySegment[segmentID], chunks.indices.contains(index) else { continue }
            let part = highlight.spans(for: segmentID)
            let marks = ReadingHighlight.Part(entryID: highlight.entryID, spans: part, isPrimary: false).marks(sideBySide: sideBySide)
            let chunk = chunks[index]
            if let extent = marks.original, let run = chunk.runs[segmentID],
               let offsets = Self.chunkOffsets(of: extent, in: run) {
                placement.painted.append(PaintedReading(chunk: index, offsets: offsets, inTranslation: false))
            }
            if let range = marks.translation, let run = chunk.translationRuns[segmentID],
               let offsets = Self.chunkOffsets(of: .range(range), in: run) {
                placement.painted.append(PaintedReading(chunk: index, offsets: offsets, inTranslation: true))
            }
        }
        guard let primary = highlight.primarySegmentID, let index = chunkIndexBySegment[primary],
              let first = placement.painted.first(where: { $0.chunk == index }) else { return placement }
        let length = Double(first.inTranslation ? (chunks[index].translation?.characters.count ?? 0) : chunks[index].text.characters.count)
        guard length > 0 else { return placement }
        let low = Double(first.offsets.lowerBound) / length
        let high = max(Double(first.offsets.upperBound) / length, low)
        placement.target = ReadingFollowMetrics.Target(key: chunks[index].id, span: low...min(high, 1))
        placement.targetInTranslation = first.inTranslation
        return placement
    }

    /// A span of a segment's stored text as chunk character offsets; the run may start with the space joining it to the segment before.
    nonisolated static func chunkOffsets(of extent: ReadingHighlight.Extent, in run: SegmentRun) -> Range<Int>? {
        guard let body = ReadingHighlightStyle.bodyRange(of: extent, in: run.rawText) else { return nil }
        let bodyCount = run.rawText.trimmingCharacters(in: .whitespacesAndNewlines).count
        let prefix = run.offsets.count - bodyCount
        guard prefix >= 0 else { return nil }
        let lower = run.offsets.lowerBound + prefix + body.lowerBound
        let upper = run.offsets.lowerBound + prefix + body.upperBound
        return upper <= run.offsets.upperBound ? lower..<upper : nil
    }

    nonisolated static func contentSignature(
        segments: [TranscriptSegment], useSpeakerColor: Bool, favoritesOnly: Bool, favorites: Set<Int>,
        translations: [Int: String], chapterOpenings: [TranscriptSegment.ID: [Chapter.ID]] = [:]
    ) -> Int {
        var hasher = Hasher()
        hasher.combine(useSpeakerColor)
        hasher.combine(favoritesOnly)
        hasher.combine(chapterOpenings)
        for seg in segments {
            hasher.combine(seg.id)
            hasher.combine(seg.text)
            hasher.combine(seg.speaker)
            // Timings are part of the render: a gap between two segments decides where a paragraph breaks.
            hasher.combine(seg.start)
            hasher.combine(seg.end)
            hasher.combine(seg.paragraphBreak)
            hasher.combine(favorites.contains(seg.id))
            hasher.combine(translations[seg.id])
        }
        return hasher.finalize()
    }

    private func applyHighlight() {
        let nextID = host.playback.currentSegmentID
        guard nextID != highlightedSegmentID else { return }
        nowChunkID = nextID.flatMap { chunkIndexBySegment[$0] }
        Self.moveHighlight(
            in: &chunks,
            chunkIndexBySegment: chunkIndexBySegment,
            from: highlightedSegmentID,
            to: nextID,
            highlightColor: DS.Color.highlightInk
        )
        highlightedSegmentID = nextID
    }

    /// Where the playing segment sits in its chunk, as a share of the chunk's text, for the follow to place.
    private func playheadTarget(for id: TranscriptSegment.ID) -> ReadingFollowMetrics.Target? {
        guard let index = chunkIndexBySegment[id], chunks.indices.contains(index) else { return nil }
        let chunk = chunks[index]
        let length = Double(chunk.text.characters.count)
        guard length > 0, let run = chunk.runs[id] else { return ReadingFollowMetrics.Target(key: chunk.id, span: 0...1) }
        let low = min(Double(run.offsets.lowerBound) / length, 1)
        let high = min(Double(run.offsets.upperBound) / length, 1)
        return ReadingFollowMetrics.Target(key: chunk.id, span: low...max(high, low))
    }

    private func playheadMoved() {
        let playback = host.playback
        guard let id = playback.currentSegmentID else {
            playhead?.expect(nil)
            return
        }
        let scroll = playback.selectionScroll(for: id, findIsOpen: host.find.isOpen)
        playhead?.followNext = scroll == .follow
        playhead?.expect(playheadTarget(for: id))
        guard scroll == .reveal, let chunkID = chunkIndexBySegment[id] else { return }
        host.readingScrolledByUser()
        withAnimation(DS.Motion.follow(reduceMotion: reduceMotion)) {
            scrollProxy.scrollTo(chunkID, anchor: .center)
        }
    }

    nonisolated static func build(
        segments: [TranscriptSegment],
        useSpeakerColor: Bool,
        primaryText: Color,
        favoriteColor: Color,
        favorites: Set<Int>,
        translations: [Int: String],
        translationColor: Color,
        chapterOpenings: [TranscriptSegment.ID: [Chapter.ID]] = [:],
        softCap: Int = ContinuousChunks.softSegmentCap,
        hardCap: Int = ContinuousChunks.hardSegmentCap,
        paragraphPause: TimeInterval = TranscriptDerive.paragraphPauseSeconds
    ) -> [Chunk] {
        var chunks: [Chunk] = []
        var text = AttributedString()
        var translated = AttributedString()
        // A paragraph break waits here until a translated line needs it, so a chunk
        // that starts with untranslated segments still lines its two columns up.
        var translatedPrefix = AttributedString()
        var lastBody = ""
        var lastTranslation = ""
        var translatedSegments = 0
        var runs: [TranscriptSegment.ID: SegmentRun] = [:]
        var translationRuns: [TranscriptSegment.ID: SegmentRun] = [:]
        var offset = 0
        var shownSpeaker: String?
        // The raw label, not the flattened one the heading shows: the manifest's speaker map is
        // keyed by what the segment carries, and the assign popover has to look it up under that.
        var chunkSpeaker: String?
        var heading: Heading?
        var chapterIDs: [Chapter.ID] = []
        var paragraphs = TranscriptParagraphBuilder.Walker(options: TranscriptParagraphBuilder.Options(
            showsSpeakers: useSpeakerColor,
            chapterOpenings: Set(chapterOpenings.keys),
            softCap: softCap,
            hardCap: hardCap,
            pause: paragraphPause
        ))

        func closeChunk() {
            guard !text.characters.isEmpty else { return }
            chunks.append(Chunk(
                id: chunks.count,
                text: text,
                translation: translatedSegments == 0 ? nil : translated,
                runs: runs,
                translationRuns: translationRuns,
                speaker: chunkSpeaker,
                heading: heading,
                chapterIDs: chapterIDs
            ))
            heading = nil
            chapterIDs = []
            text = AttributedString()
            translated = AttributedString()
            translatedPrefix = AttributedString()
            translatedSegments = 0
            runs = [:]
            translationRuns = [:]
            offset = 0
        }

        for seg in segments {
            let body = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            let opening = paragraphs.next(seg)
            if let opened = chapterOpenings[seg.id] {
                closeChunk()
                chapterIDs = opened
            }
            switch opening {
            case .turn:
                closeChunk()
                let label = SegmentCard.speakerLabel(for: seg.speaker)
                heading = Heading(label: label, start: seg.start)
                shownSpeaker = label
                chunkSpeaker = seg.speaker
            case .chapter:
                heading = Heading(label: useSpeakerColor ? shownSpeaker : nil, start: seg.start)
            case .voice:
                closeChunk()
                heading = Heading(label: nil, start: seg.start)
            case .cap:
                closeChunk()
            case .pause:
                // A blank line, not padding between views: the break has to land in the copied text too.
                let separator = AttributedString("\n\n")
                offset += separator.characters.count
                text.append(separator)
                if !translated.characters.isEmpty { translatedPrefix.append(separator) }
            case nil:
                break
            }
            let startsLine = text.characters.isEmpty || text.characters.last == "\n"
            let isFavorite = favorites.contains(seg.id)
            if isFavorite {
                var star = AttributedString(startsLine ? "★ " : " ★ ")
                star.foregroundColor = favoriteColor
                offset += star.characters.count
                text.append(star)
            }
            var piece = AttributedString(startsLine || isFavorite ? body : ScriptSpacing.separator(between: lastBody, and: body) + body)
            piece.foregroundColor = primaryText
            piece.link = URL(string: "parola-seek://\(seg.id)")
            let length = piece.characters.count
            runs[seg.id] = SegmentRun(offsets: offset..<offset + length, baseColor: primaryText, rawText: seg.text)
            offset += length
            text.append(piece)
            lastBody = body
            if let translation = translations[seg.id]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !translation.isEmpty {
                translated.append(translatedPrefix)
                translatedPrefix = AttributedString()
                let startsTranslatedLine = translated.characters.isEmpty || translated.characters.last == "\n"
                var translatedPiece = AttributedString(
                    startsTranslatedLine ? translation : ScriptSpacing.separator(between: lastTranslation, and: translation) + translation
                )
                translatedPiece.foregroundColor = translationColor
                translatedPiece.link = piece.link
                let translatedStart = translated.characters.count
                translationRuns[seg.id] = SegmentRun(
                    offsets: translatedStart..<translatedStart + translatedPiece.characters.count,
                    baseColor: translationColor,
                    rawText: translations[seg.id] ?? translation
                )
                translated.append(translatedPiece)
                lastTranslation = translation
                translatedSegments += 1
            }
        }
        closeChunk()
        return chunks
    }

    /// Painted per row, not in the stored chunks: only the paragraphs on screen pay, and the playhead's tint survives.
    static func searched(
        _ chunk: Chunk,
        matches: (TranscriptSegment.ID) -> [TranscriptMatch],
        currentMatchID: TranscriptMatch.ID?
    ) -> AttributedString {
        var text = chunk.text
        for (segmentID, run) in chunk.runs {
            let segmentMatches = matches(segmentID)
            guard !segmentMatches.isEmpty else { continue }
            TranscriptSearchHighlight.paint(
                in: &text,
                runOffsets: run.offsets,
                rawText: run.rawText,
                matches: segmentMatches,
                currentMatchID: currentMatchID
            )
        }
        return text
    }

    nonisolated static func chunkIndexBySegment(for chunks: [Chunk]) -> [TranscriptSegment.ID: Int] {
        var index: [TranscriptSegment.ID: Int] = [:]
        for chunk in chunks {
            for id in chunk.runs.keys { index[id] = chunk.id }
        }
        return index
    }

    static func moveHighlight(
        in chunks: inout [Chunk],
        chunkIndexBySegment: [TranscriptSegment.ID: Int],
        from previousID: TranscriptSegment.ID?,
        to nextID: TranscriptSegment.ID?,
        highlightColor: Color
    ) {
        if let previousID, let i = chunkIndexBySegment[previousID], chunks.indices.contains(i),
           let run = chunks[i].runs[previousID] {
            recolor(&chunks[i].text, offsets: run.offsets, color: run.baseColor)
        }
        if let nextID, let i = chunkIndexBySegment[nextID], chunks.indices.contains(i),
           let run = chunks[i].runs[nextID] {
            recolor(&chunks[i].text, offsets: run.offsets, color: highlightColor)
        }
    }

    private static func recolor(_ text: inout AttributedString, offsets: Range<Int>, color: Color?) {
        let chars = text.characters
        guard
            let lo = chars.index(chars.startIndex, offsetBy: offsets.lowerBound, limitedBy: chars.endIndex),
            let hi = chars.index(chars.startIndex, offsetBy: offsets.upperBound, limitedBy: chars.endIndex)
        else { return }
        text[lo..<hi].foregroundColor = color
    }
}

/// Reads the playhead so the chunk list's own body doesn't; the highlight moves and the scroll follows from here.
private struct ChunkFollower: View {
    let host: TranscriptHost
    let moveHighlight: () -> Void
    let moveReading: () -> Void
    let reveal: () async -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        let playback = host.playback
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: playback.currentSegmentID) { _, _ in moveHighlight() }
            .onChange(of: host.readingKey == nil ? nil : model.readingHighlights(), initial: true) { _, _ in moveReading() }
            .task(id: playback.pendingRevealSegmentID) { await reveal() }
    }
}
