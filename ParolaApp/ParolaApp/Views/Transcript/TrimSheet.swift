import SwiftUI
import ParolaCore

/// Trim Audio: where the recording starts and ends and what goes from its middle, heard before anything is cut.
struct TrimSheet: View {
    let request: TrimSheetRequest
    private let width: CGFloat

    @Environment(AppModel.self) private var model
    @State private var loaded: Loaded?
    @State private var draft: TrimDraft
    @State private var selected: TrimDraft.Edge = .start
    @State private var preview = TrimPreview()
    @State private var failure: String?
    /// Set as the sheet opens when no cut could trim the recording; it then says why and offers only Done.
    @State private var refusal: String?
    @State private var trimming: Task<Void, Never>?

    static let width: CGFloat = 600
    static let pictureHeight: CGFloat = 220
    private static let planRate = 48_000.0

    struct Loaded {
        let transcript: Transcript
        let flags: [EntryFlag]
        var takeNotes: [TakeNote] = []
        let media: URL
        let peaks: LoudnessPeaks?
        var frames: VideoFrames?
        /// What moves to Recently Deleted, shown for a recording with a picture.
        var originalBytes: Int64?
    }

    /// `loaded`, `draft` and `refusal` stand in for what the sheet reads from the library, and `width` for a narrow window, in a render of it.
    init(
        request: TrimSheetRequest, loaded: Loaded? = nil, draft: TrimDraft? = nil, refusal: String? = nil, width: CGFloat = TrimSheet.width
    ) {
        self.request = request
        self.width = width
        _loaded = State(initialValue: loaded)
        _refusal = State(initialValue: refusal)
        _draft = State(initialValue: draft ?? TrimDraft(duration: 0, transcript: nil))
    }

    var body: some View {
        SheetFrame(
            title: "Trim Audio",
            onClose: close,
            content: { contentBody },
            footer: { footerBody }
        )
        .sheetSize(width: width, minHeight: 360, maxHeight: 720)
        .footerHasCancel()
        .task(id: request.id) { await load() }
        .task(id: request.id) { refusal = await model.trimSheetRefusal(for: request.entryID) }
        .task(id: cueKey) { await cuePicture() }
        .onDisappear { preview.stop() }
        .onKeyPress(.space) {
            playAroundSelection()
            return .handled
        }
        .axBranch("TrimAudio")
    }

    private var isRunning: Bool {
        model.entryTrims.isTrimming(request.entryID)
    }

    // MARK: - Content

    @ViewBuilder
    private var contentBody: some View {
        if let refusal {
            Text(verbatim: refusal)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.primaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(DS.Spacing.regular)
                .axLeaf("TrimAudio.Text.Refusal")
        } else if let loaded {
            VStack(alignment: .leading, spacing: DS.Spacing.regular) {
                if loaded.frames != nil {
                    PlayerSurface(player: preview.player)
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .background(.black)
                        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.regular, style: .continuous))
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.pictureHeight)
                        .accessibilityLabel("Picture at the selected edge")
                        .axLeaf("TrimAudio.Picture")
                }
                TrimStrip(
                    draft: $draft, selected: $selected, peaks: loaded.peaks,
                    flags: loaded.flags.map(\.time), chapters: loaded.transcript.chapterList.map(\.start)
                )
                .disabled(isRunning)
                context
                playRow
                TrimTimeFields(draft: $draft, selected: $selected)
                    .disabled(isRunning)
                impactLines(loaded)
            }
            .padding(DS.Spacing.regular)
        } else if let failure {
            Text(verbatim: failure)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.dangerText)
                .padding(DS.Spacing.regular)
                .axLeaf("TrimAudio.Text.Failure")
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, minHeight: TrimStrip.height)
                .padding(DS.Spacing.regular)
        }
    }

    private var context: some View {
        let words = draft.context(at: draft.time(of: selected) ?? 0)
        return HStack(spacing: DS.Spacing.small) {
            Text(verbatim: TrimStrip.name(of: selected, in: draft))
                .font(DS.Font.caption)
                .foregroundStyle(DS.Color.secondaryText)
            Text(verbatim: Self.contextLine(before: words.before, after: words.after))
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.primaryText)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .axLeaf("TrimAudio.Text.Context")
    }

    nonisolated static func contextLine(before: String, after: String) -> String {
        let lead = before.isEmpty ? "" : "…" + before
        let tail = after.isEmpty ? "" : after + "…"
        return [lead, "‖", tail].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private var playRow: some View {
        HStack(spacing: DS.Spacing.small) {
            Button {
                if preview.isPlaying { preview.stop() } else { playAroundSelection() }
            } label: {
                Label(preview.isPlaying ? "Stop" : "Play", systemImage: preview.isPlaying ? "stop.fill" : "play.fill")
            }
            .help("Play 3 seconds either side of the selected edge, as the trim would leave it (Space)")
            .axLeaf("TrimAudio.Button.Play")
            Button("Play Result") { playResult() }
                .axLeaf("TrimAudio.Button.PlayResult")
            Spacer(minLength: DS.Spacing.small)
            Button("Trim to Speech") { draft.trimToSpeech() }
                .disabled(draft.words.isEmpty || isRunning)
                .help("Keep from half a second before the first word to half a second after the last")
                .axLeaf("TrimAudio.Button.TrimToSpeech")
        }
        .buttonStyle(DSPillButtonStyle(kind: .quiet, size: .compact))
        .disabled(loaded == nil || isRunning)
    }

    @ViewBuilder
    private func impactLines(_ loaded: Loaded) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            Divider().padding(.bottom, DS.Spacing.tight)
            if let plan = draft.plan(sampleRate: Self.planRate) {
                let impact = TrimImpact(plan: plan, transcript: loaded.transcript, flags: loaded.flags, takeNotes: loaded.takeNotes)
                Text(verbatim: TrimSheetCopy.impact(impact))
                    .font(DS.Font.body)
                    .monospacedDigit()
                    .axLeaf("TrimAudio.Text.Impact")
                if let stale = TrimSheetCopy.stale(impact.staleParts) {
                    Text(verbatim: stale)
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .axLeaf("TrimAudio.Text.Stale")
                }
                if loaded.frames != nil {
                    Text(verbatim: TrimSheetCopy.reencoding())
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .axLeaf("TrimAudio.Text.Reencoding")
                }
            } else {
                Text("Drag an edge, type a time or add a cut to choose what goes.")
                    .font(DS.Font.body)
                    .foregroundStyle(DS.Color.secondaryText)
                    .axLeaf("TrimAudio.Text.Impact")
            }
            Text(verbatim: TrimSheetCopy.original(days: AppModel.trashRetentionDays, bytes: loaded.originalBytes))
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .axLeaf("TrimAudio.Text.Original")
            if let failure {
                Text(verbatim: failure)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.dangerText)
                    .axLeaf("TrimAudio.Text.Failure")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Footer

    @ViewBuilder
    private var footerBody: some View {
        if refusal != nil {
            HStack {
                Spacer()
                Button("Done", action: close)
                    .sheetPrimaryAction()
                    .keyboardShortcut(.defaultAction)
                    .axLeaf("TrimAudio.Button.Done")
            }
        } else {
            editingFooter
        }
    }

    private var editingFooter: some View {
        HStack(spacing: DS.Spacing.small) {
            if let running = model.entryTrims.running[request.entryID] {
                if width >= Self.width {
                    ProgressView(value: running.progress)
                        .frame(width: 96)
                }
                Text(verbatim: TrimSheetCopy.progress(running.progress, elapsed: Date().timeIntervalSince(running.started)))
                    .font(DS.Font.secondaryDigits)
                    .foregroundStyle(DS.Color.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .axLeaf("TrimAudio.Text.Progress")
            }
            Spacer()
            Button("Cancel", action: close)
                .sheetSecondaryAction()
                .keyboardShortcut(.cancelAction)
                .axLeaf("TrimAudio.Button.Cancel")
            Button("Trim", action: trim)
                .sheetPrimaryAction()
                .keyboardShortcut(.defaultAction)
                .disabled(loaded == nil || !draft.removesSomething || isRunning)
                .axLeaf("TrimAudio.Button.Trim")
        }
    }

    // MARK: - Actions

    private func load() async {
        guard loaded == nil else { return }
        if model.selectedEntryID == request.entryID { _ = await model.flushPendingTranscriptSave() }
        guard let opened = try? await model.library.load(request.entryID),
              let media = opened.document.audioURL else {
            failure = model.trimBlocker(for: request.entryID) ?? AppModel.trimFailure(TrimRefusal.noAudio)
            return
        }
        let transcript = opened.document.transcript
        let duration = opened.entry.durationSeconds ?? transcript.durationSeconds ?? 0
        let frames = try? await VideoFrames.load(media)
        let bytes = frames == nil ? nil : LibraryStore.mediaBytes(in: opened.entry.bundleURL)
        var fresh = TrimDraft(duration: duration, transcript: transcript, frames: frames)
        fresh.addCuts(forLines: request.lines)
        if let first = fresh.cuts.first { selected = .cutFrom(first.id) }
        draft = fresh
        let entry = opened.entry
        loaded = Loaded(
            transcript: transcript, flags: entry.flags, takeNotes: entry.takeNotes, media: media, peaks: nil, frames: frames, originalBytes: bytes
        )
        let peaks = await model.loudness.peaks(for: media)
        loaded = Loaded(
            transcript: transcript, flags: entry.flags, takeNotes: entry.takeNotes, media: media, peaks: peaks, frames: frames, originalBytes: bytes
        )
    }

    /// The edge's time on the trimmed recording and the parts kept, so the picture follows a drag or a typed time.
    private var cueKey: [Double] {
        guard loaded?.frames != nil, let kept = keptRanges(), let time = draft.time(of: selected) else { return [] }
        return kept.flatMap { [$0.lowerBound, $0.upperBound] } + [draft.plan(sampleRate: Self.planRate)?.time(of: time) ?? time]
    }

    private func cuePicture() async {
        guard let loaded, let at = cueKey.last, let kept = keptRanges() else { return }
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        preview.cue(media: loaded.media, kept: kept, frames: loaded.frames, at: at)
    }

    private func keptRanges() -> [Range<Double>]? {
        draft.plan(sampleRate: Self.planRate)?.kept ?? (draft.duration > 0 ? [0..<draft.duration] : nil)
    }

    private func playAroundSelection() {
        guard let loaded, let kept = keptRanges(), let time = draft.time(of: selected) else { return }
        let at = draft.plan(sampleRate: Self.planRate)?.time(of: time) ?? time
        preview.play(media: loaded.media, kept: kept, frames: loaded.frames, from: at - TrimPreview.around, to: at + TrimPreview.around)
    }

    private func playResult() {
        guard let loaded, let kept = keptRanges() else { return }
        preview.play(media: loaded.media, kept: kept, frames: loaded.frames, from: 0, to: nil)
    }

    private func trim() {
        guard draft.removesSomething, trimming == nil else { return }
        preview.stop()
        failure = nil
        let ranges = draft.removed
        let id = request.entryID
        trimming = Task { @MainActor in
            defer { trimming = nil }
            do {
                try await model.trimAudio(of: id, removing: ranges)
                if model.entryTrims.sheet?.id == request.id { model.entryTrims.sheet = nil }
            } catch let notDone as TrimNotDone {
                failure = notDone.reason
            } catch {
                failure = AppModel.trimFailure(error)
            }
        }
    }

    private func close() {
        preview.stop()
        model.closeTrimSheet()
    }
}

/// Start, End and a From–To pair for each cut, typed as `m:ss.s` or `h:mm:ss.s`. A typed time doesn't snap.
struct TrimTimeFields: View {
    @Binding var draft: TrimDraft
    @Binding var selected: TrimDraft.Edge

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            HStack(spacing: DS.Spacing.medium) {
                labelled("Start", edge: .start)
                labelled("End", edge: .end)
                Spacer(minLength: 0)
            }
            ForEach(Array(draft.cuts.enumerated()), id: \.element.id) { index, cut in
                HStack(spacing: DS.Spacing.small) {
                    Text("Cut \(index + 1)")
                        .font(DS.Font.body)
                        .frame(minWidth: 44, alignment: .leading)
                    TrimTimeField(draft: $draft, selected: $selected, edge: .cutFrom(cut.id))
                    Text(verbatim: "–")
                        .foregroundStyle(DS.Color.secondaryText)
                    TrimTimeField(draft: $draft, selected: $selected, edge: .cutTo(cut.id))
                    Button {
                        draft.removeCut(cut.id)
                        selected = .start
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(GlyphButtonStyle())
                    .help("Keep this part")
                    .accessibilityLabel("Keep this part")
                    .axLeaf("TrimAudio.Button.KeepPart")
                    Spacer(minLength: 0)
                }
            }
            Button("Add Cut", systemImage: "plus") {
                let id = draft.addCut()
                selected = .cutFrom(id)
            }
            .buttonStyle(DSPillButtonStyle(kind: .quiet, size: .compact))
            .disabled(draft.end - draft.start < 1)
            .axLeaf("TrimAudio.Button.AddCut")
        }
    }

    private func labelled(_ title: LocalizedStringKey, edge: TrimDraft.Edge) -> some View {
        HStack(spacing: DS.Spacing.small) {
            Text(title)
                .font(DS.Font.body)
                .frame(minWidth: 44, alignment: .leading)
            TrimTimeField(draft: $draft, selected: $selected, edge: edge)
        }
    }
}

/// One typed time; it takes effect on Return or when it loses focus, and a time it can't read is put back.
struct TrimTimeField: View {
    @Binding var draft: TrimDraft
    @Binding var selected: TrimDraft.Edge
    let edge: TrimDraft.Edge

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(TrimStrip.name(of: edge, in: draft), text: $text)
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .font(DS.Font.bodyDigits)
            .frame(width: 92)
            .focused($focused)
            .onSubmit(commit)
            .onChange(of: focused) { _, isFocused in
                if isFocused { selected = edge } else { commit() }
            }
            .onChange(of: draft.time(of: edge), initial: true) { _, time in
                if !focused, let time { text = TrimDraft.fieldText(time) }
            }
            .axLeaf("TrimAudio.TextField.\(Self.leaf(edge))")
    }

    private func commit() {
        if let seconds = TrimDraft.parse(text) {
            draft.set(edge, to: seconds, snapping: false)
        }
        if let time = draft.time(of: edge) { text = TrimDraft.fieldText(time) }
    }

    private static func leaf(_ edge: TrimDraft.Edge) -> String {
        switch edge {
        case .start: "Start"
        case .end: "End"
        case .cutFrom: "CutFrom"
        case .cutTo: "CutTo"
        }
    }
}
