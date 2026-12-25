import SwiftUI
import ParolaCore

struct TranscriptDetailView: View {
    let entryID: LibraryEntry.ID
    var onClosed: () -> Void = {}
    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var playback
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var loaded: LoadedEntry?
    /// Kept apart from `loaded`: after a rename the reloaded entry compares equal to the old one (LibraryEntry compares by id).
    @State private var title = ""
    @State private var loadError: String?
    @State private var showingChat: Bool = false
    @State private var showingSpeakers: Bool = false
    /// The line whose speaker is being named.
    @State private var namingLine: TranscriptSegment?
    @State private var showingLabels = false
    @State private var isFinding = false
    @State private var query: String = ""
    @State private var find = TranscriptFindState()
    @State private var selectedSpeaker: String?
    @State private var speakers: [String] = []
    @State private var speakerSpans: [SpeakerSpan] = []
    @State private var filtered: [TranscriptSegment] = []
    @State private var transcriptIsEmpty = false
    @State private var shareText = ""
    @State private var shareTextTask: Task<Void, Never>?
    @State private var favorites: Set<Int> = []
    @State private var titleVisible = false
    @State private var renaming = false
    @State private var renameText = ""
    @State private var confirmingDelete = false
    @State private var confirmingAudioDelete = false
    @State private var confirmingTranscribeAgain = false
    /// The run has ended and its text is being read from the library.
    @State private var awaitsText = false
    @State private var ignoringPhrase: String?
    @State private var notes: NotesDraft?
    @State private var part = TranscriptPart.transcript
    /// Goes up with each Add Note, which puts the keyboard in a new line.
    @State private var writeRequest = 0
    @FocusState private var focusedNote: TakeNote.ID?
    @Environment(\.verticalSizeClass) private var vSize

    var body: some View {
        Group {
            if let loaded {
                content(loaded)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { toolbarContent(loaded) }
                    .task(id: query) {
                        await find.queryChanged(query, in: filtered)
                    }
                    .onChange(of: selectedSpeaker) { _, _ in
                        recomputeFiltered(resetsPosition: true)
                    }
                    .sheet(isPresented: $showingChat) {
                        ChatSheet(entry: loaded.entry, transcript: loaded.document.transcript) { show($0) }
                            .environment(model)
                            .presentationDetents([.large])
                            .failureAlert()
                    }
                    .sheet(item: promptOutput) { output in
                        PromptOutputSheet(output: output, transcriptTitle: title)
                            .halfHeightSheet()
                            .failureAlert()
                    }
                    .sheet(isPresented: $showingSpeakers) {
                        SpeakersSheet(
                            entryID: loaded.entry.id,
                            transcript: loaded.document.transcript
                        ) { show($0) }
                        .environment(model)
                        .halfHeightForm()
                        .failureAlert(.quietSheet)
                    }
                    .sheet(item: $namingLine) { line in
                        if let speaker = line.speaker {
                            NameSpeakerSheet(entryID: loaded.entry.id, transcript: loaded.document.transcript, line: line, speaker: speaker) { show($0) }
                                .environment(model)
                                .halfHeightForm()
                                .failureAlert(.quietSheet)
                        }
                    }
                    .sheet(isPresented: $showingLabels) {
                        LabelsSheet(entry: loaded.entry)
                            .environment(model)
                            .halfHeightForm()
                            .failureAlert()
                    }
                    .alert("Rename", isPresented: $renaming) {
                        TextField("Title", text: $renameText)
                        Button("Rename") { rename(to: renameText) }
                        Button("Cancel", role: .cancel) {}
                    }
                    .alert("Transcribe this recording again?", isPresented: $confirmingTranscribeAgain) {
                        Button("Transcribe Again") { transcribe(loaded) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        if Self.summary(of: loaded) == nil, !hasChat {
                            Text("The new text replaces this one, your edits and speaker names included. Line notes and stars stay.")
                        } else {
                            Text("The new text replaces this one, your edits and speaker names included. Line notes, stars, the summary and the chat stay.")
                        }
                    }
                    .alert(AudioDeletionCopy.title(for: loaded.entry), isPresented: $confirmingAudioDelete) {
                        Button("Delete Audio", role: .destructive) { deleteAudio() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(AudioDeletionCopy.message)
                    }
                    .alert("Ignore this phrase?", isPresented: Binding(get: { ignoringPhrase != nil }, set: { if !$0 { ignoringPhrase = nil } })) {
                        TextField("Phrase", text: Binding(get: { ignoringPhrase ?? "" }, set: { ignoringPhrase = $0 }))
                        Button("Cancel", role: .cancel) { ignoringPhrase = nil }
                        Button("Ignore Phrase") {
                            if let phrase = ignoringPhrase { model.ignorePhrase(phrase) }
                            ignoringPhrase = nil
                        }
                    } message: {
                        Text("New transcripts will leave out any line that says only this. This transcript stays as it is.")
                    }
                    .onChange(of: model.libraryRevision) { _, _ in
                        guard let listedEntry else { return }
                        title = LibraryEntryDisplay.listTitle(for: listedEntry, showsAITitle: .unlessNamed)
                        if focusedNote == nil { notes?.adopt(listedEntry.takeNotes) }
                    }
                    .onChange(of: part) { _, shown in
                        if shown != .transcript { endFinding() }
                        if shown != .notes { writeRequest = 0 }
                    }
                    .onChange(of: model.summaries.isWriting(entryID)) { _, writing in
                        if !writing { Task { await reload() } }
                    }
                    .onChange(of: listedAudioDeletedAt) { _, deleted in
                        guard deleted != nil, loaded.entry.audioDeletedAt == nil else { return }
                        Task { await reload() }
                    }
            } else if let loadError {
                ContentUnavailableView(
                    "Couldn’t Open Transcript",
                    systemImage: "exclamationmark.triangle",
                    description: Text(loadError)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView()
            }
        }
        .task(id: entryID) {
            do {
                let result = try await model.library.load(entryID)
                guard !Task.isCancelled else { return }
                model.markOpened(entryID)
                favorites = Set(result.entry.manifest.favoriteSegments)
                openNotes(of: result)
                install(result)
                recomputeFiltered()
                playback.load(
                    audioURL: result.document.audioURL,
                    transcript: result.document.transcript,
                    of: entryID
                )
            } catch {
                loadError = FailureText.message(for: error)
            }
        }
        .onChange(of: model.coordinator.transcribingEntryID) { previous, current in
            guard previous == entryID, current != entryID else { return }
            awaitsText = true
            Task {
                await reload()
                awaitsText = false
            }
        }
        .onDisappear {
            guard playback.entryID == entryID else { return }
            playback.pause()
            playback.cancelIndexing()
        }
        .onDisappear { model.summaries.forgetFailure(of: entryID) }
    }

    private func content(_ loaded: LoadedEntry) -> some View {
        let showSpeaker = Self.showsSpeakerLabels(speakerCount: speakers.count)
        let measure = hSize == .regular ? DS.Layout.readingMeasure(typeSize) : nil
        let header = TranscriptHeader(
            entry: loaded.entry,
            title: title,
            summary: part == .summary ? nil : (listedEntry ?? loaded.entry).shortSummary,
            labels: (listedEntry ?? loaded.entry).labels,
            onLabels: { showingLabels = true },
            missesWords: loaded.entry.holdsLiveText && model.coordinator.transcribingEntryID != entryID && !awaitsText,
            onTranscribe: loaded.document.audioURL == nil ? nil : { confirmingTranscribeAgain = true },
            transcript: loaded.document.transcript,
            speakerCount: speakers.count,
            speakers: speakers,
            showsSpeakerChips: showSpeaker && part == .transcript,
            selectedSpeaker: $selectedSpeaker,
            parts: parts(of: loaded),
            part: $part
        )
        return Group {
            if part == .summary {
                SummaryPane(
                    header: header, summary: Self.summary(of: loaded), title: title,
                    isWriting: model.summaries.isWriting(entryID), failure: model.summaries.failures[entryID],
                    measure: measure, titleVisible: $titleVisible,
                    write: model.intelligence.isOffered ? { model.summaries.start(for: entryID) } : nil,
                    stop: {
                        model.summaries.stop(entryID)
                        if Self.summary(of: loaded) == nil { part = .transcript }
                    }
                )
            } else if part == .notes, let notes {
                NotesPane(
                    header: header, draft: notes, focused: $focusedNote, writeRequest: writeRequest,
                    measure: measure, titleVisible: $titleVisible
                )
            } else {
                transcript(loaded, header: header, showSpeaker: showSpeaker, measure: measure)
            }
        }
        .environment(\.speakerSlots, DS.speakerSlots(labels: speakers))
        .safeAreaInset(edge: .top) {
            if let running = model.runningPrompt, running.entryID == entryID {
                WorkCapsule(stop: { model.stopPrompt() }) { Text("Working on “\(running.name)”…") }
            } else if model.coordinator.transcribingEntryID == loaded.entry.id, !Self.isUntranscribed(loaded.document) {
                VStack(spacing: DS.Spacing.small) {
                    WorkCapsule(stop: { model.coordinator.cancelFileTranscription() }) {
                        RunWords(phase: model.coordinator.phase, progress: model.coordinator.progress)
                    }
                    if let note = model.backgroundRuns.foregroundOnlyNote ?? model.backgroundRuns.timeNote {
                        Text(verbatim: note)
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, DS.Spacing.medium)
                            .padding(.vertical, DS.Spacing.small)
                            .glassEffect(.regular, in: .rect(cornerRadius: DS.Radius.card))
                            .padding(.horizontal, DS.Layout.screenMargin)
                    }
                }
            }
        }
        .safeAreaBar(edge: .bottom) {
            if isFinding {
                FindBar(query: $query, find: find, isPresented: $isFinding)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if playback.hasAudio, !writingNeedsTheRoom {
                PlayerBar(
                    audioURL: loaded.document.audioURL,
                    favoriteTimes: loaded.document.transcript.segments.filter { favorites.contains($0.id) }.map(\.start),
                    speakerSpans: speakerSpans,
                    speakerSlots: DS.speakerSlots(labels: speakers)
                )
            }
        }
        // Soft, the lines scrolling under the player show through its bars.
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        .animation(.easeInOut(duration: 0.25), value: isFinding)
    }

    /// The keyboard leaves too little height for the player and a line of notes both.
    private var writingNeedsTheRoom: Bool {
        focusedNote != nil && (vSize == .compact || typeSize.isAccessibilitySize)
    }

    private func transcript(
        _ loaded: LoadedEntry, header: TranscriptHeader, showSpeaker: Bool, measure: CGFloat?
    ) -> some View {
        TranscriptScrollView(
            header: header,
            segments: filtered,
            isEmpty: transcriptIsEmpty,
            offersTranscribe: Self.isUntranscribed(loaded.document),
            isBusy: model.coordinator.isOccupied,
            run: model.coordinator.transcribingEntryID == loaded.entry.id || awaitsText ? model.coordinator : nil,
            failure: model.coordinator.transcriptionFailure(of: loaded.entry.id),
            onTranscribe: { transcribe(loaded) },
            showSpeaker: showSpeaker,
            query: find.appliedQuery,
            matchingSet: find.matchSet,
            targetMatchID: find.targetMatchID,
            favorites: favorites,
            notes: loaded.entry.segmentNotes,
            measure: measure,
            titleVisible: $titleVisible,
            onToggleFavorite: toggleFavorite,
            onRenameSpeaker: { if $0.speaker == nil { showingSpeakers = true } else { namingLine = $0 } },
            onIgnorePhrase: { ignoringPhrase = $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        )
    }

    @ToolbarContentBuilder
    private func toolbarContent(_ loaded: LoadedEntry) -> some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Text(title)
                .font(.headline)
                .lineLimit(1)
                .opacity(titleVisible ? 1 : 0)
                .animation(.easeOut(duration: 0.2), value: titleVisible)
        }
        if !transcriptIsEmpty {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if model.intelligence.isOffered { promptMenu(loaded) }
                if model.intelligence.isOffered || hasChat {
                    Button { showingChat = true } label: {
                        Image(systemName: "bubble.left.and.text.bubble.right")
                    }
                    .accessibilityLabel(Text("Chat"))
                }
                ShareLink(item: shareText)
                    .disabled(shareText.isEmpty)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            moreMenu(loaded)
        }
    }

    private func promptMenu(_ loaded: LoadedEntry) -> some View {
        Menu {
            Button("Summarize") { summarize(loaded) }
            Divider()
            prompts(.often, on: loaded)
            Button("YouTube Chapters") {
                model.generateYouTubeChapters(for: loaded.document.transcript, of: entryID)
            }
            Divider()
            Menu("Rewrite") { prompts(.rewrite, on: loaded) }
            Menu("Translate") { prompts(.translate, on: loaded) }
            Menu("More") { prompts(.more, on: loaded) }
        } label: {
            if let running = model.runningPrompt, running.entryID != entryID {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "sparkles")
            }
        }
        .disabled(model.isRunningPrompt)
        .accessibilityLabel(Text("Prompts"))
    }

    private func prompts(_ group: PromptGroup, on loaded: LoadedEntry) -> some View {
        ForEach(group.prompts) { prompt in
            Button(prompt.displayName()) {
                model.runPrompt(prompt, on: loaded.document.transcript, of: entryID)
            }
        }
    }

    private func moreMenu(_ loaded: LoadedEntry) -> some View {
        Menu {
            if !transcriptIsEmpty {
                Button {
                    part = .transcript
                    isFinding = true
                } label: { Label("Find in Transcript", systemImage: "magnifyingglass") }
                Button { UIPasteboard.general.string = shareText } label: {
                    Label("Copy Transcript", systemImage: "doc.on.doc")
                }
                .disabled(shareText.isEmpty)
            }
            if playback.hasAudio {
                Menu {
                    Picker("Playback Speed", selection: Binding(get: { playback.rate }, set: { playback.setRate($0) })) {
                        ForEach(Self.playbackRates, id: \.self) { rate in
                            Text(Self.rateLabel(rate)).tag(rate)
                        }
                    }
                } label: {
                    Label("Playback Speed", systemImage: "gauge.with.dots.needle.33percent")
                }
            }
            Divider()
            Button {
                part = .notes
                writeRequest += 1
            } label: { Label("Add Note", systemImage: "note.text.badge.plus") }
            Button {
                renameText = title
                renaming = true
            } label: { Label("Rename…", systemImage: "pencil") }
            Button { showingLabels = true } label: { Label("Labels…", systemImage: "tag") }
            if !speakers.isEmpty {
                Button { showingSpeakers = true } label: { Label("Speakers…", systemImage: "person.2") }
            }
            if loaded.document.audioURL != nil, !Self.isUntranscribed(loaded.document) {
                Button { confirmingTranscribeAgain = true } label: { Label("Transcribe Again", systemImage: "waveform") }
                    .disabled(model.coordinator.isOccupied)
            }
            Divider()
            if model.canDeleteAudio(of: listedEntry ?? loaded.entry) {
                Button(role: .destructive) { confirmingAudioDelete = true } label: {
                    Label("Delete Audio…", systemImage: "speaker.slash")
                }
            }
            Button(role: .destructive) { confirmingDelete = true } label: { Label("Delete", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel(Text("More"))
        .confirmationDialog("Delete this transcript?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                model.deleteEntry(entryID)
                onClosed()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    static let playbackRates: [Float] = [0.75, 1, 1.25, 1.5, 2]

    static func rateLabel(_ rate: Float) -> String {
        "\(rate.formatted(.number.precision(.fractionLength(0...2))))×"
    }

    static func isUntranscribed(_ document: ParolaDocument) -> Bool {
        let transcript = document.transcript
        return transcript.segments.isEmpty && transcript.modelName.isEmpty && document.audioURL != nil
    }

    private func transcribe(_ loaded: LoadedEntry) {
        guard let audio = loaded.document.audioURL else { return }
        Task {
            do {
                let edits = try await model.library.edits(of: entryID)
                let replaced = await model.coordinator.transcribeEntry(entryID, audio: audio, replacing: edits)
                guard !replaced, !Self.isUntranscribed(loaded.document) else { return }
                if let failure = model.coordinator.transcriptionFailure(of: entryID) {
                    model.lastError = failure
                } else if try await model.library.edits(of: entryID) != edits {
                    throw LibraryStore.LibraryError.staleContent(entryID)
                }
            } catch {
                model.lastError = FailureText.message(for: error)
            }
        }
    }

    private var listedEntry: LibraryEntry? {
        model.libraryEntries.first { $0.id == entryID }
    }

    /// Another transcript's result waits for that transcript's own page.
    private var promptOutput: Binding<AppModel.PromptOutput?> {
        Binding(
            get: { model.promptOutput.flatMap { $0.entryID == entryID ? $0 : nil } },
            set: { if $0 == nil, model.promptOutput?.entryID == entryID { model.promptOutput = nil } }
        )
    }

    private var listedAudioDeletedAt: Date? { model.audioDeletions[entryID] ?? listedEntry?.audioDeletedAt }

    private func deleteAudio() {
        playback.pause()
        Task {
            guard await model.deleteAudio(of: entryID) != nil else { return }
            await reload()
        }
    }

    private func reload() async {
        guard let reloaded = try? await model.library.load(entryID), let before = loaded?.document else { return }
        favorites = Set(reloaded.entry.manifest.favoriteSegments)
        install(reloaded)
        recomputeFiltered()
        let after = reloaded.document
        guard playback.entryID == entryID,
              after.audioURL != before.audioURL || after.transcript.segments != before.transcript.segments else { return }
        playback.load(audioURL: after.audioURL, transcript: after.transcript, of: entryID)
    }

    private func rename(to name: String) {
        Task {
            await model.renameEntry(entryID, to: name)
            guard let reloaded = try? await model.library.load(entryID), reloaded.entry.id == loaded?.entry.id else { return }
            install(reloaded)
        }
    }

    /// An entry that holds nothing else opens on its notes.
    private func openNotes(of opened: LoadedEntry) {
        notes?.leave()
        notes = NotesDraft(
            library: model.library, entry: opened.entry, now: { [playback] in playback.currentTime },
            saved: { [weak model] in model?.entryEditEnded($0) }
        )
        writeRequest = 0
        let notesAlone = !opened.entry.takeNotes.isEmpty && opened.document.audioURL == nil && AppModel.hasNoWords(opened.entry)
        part = notesAlone ? .notes : .transcript
    }

    /// The one there is, or a new one.
    private func summarize(_ loaded: LoadedEntry) {
        if Self.summary(of: loaded) == nil { model.summaries.start(for: entryID) }
        part = .summary
    }

    private static func summary(of loaded: LoadedEntry) -> Summary? {
        loaded.document.transcript.summary.flatMap { $0.isBlank ? nil : $0 }
    }

    private var hasChat: Bool { loaded?.document.transcript.chatHistory?.isEmpty == false }

    /// A part stays while it is on screen, even with nothing in it yet.
    private func parts(of loaded: LoadedEntry) -> [TranscriptPart] {
        let summarized = Self.summary(of: loaded) != nil || model.summaries.isWriting(entryID) || model.summaries.failures[entryID] != nil
        return TranscriptPart.allCases.filter {
            switch $0 {
            case .transcript: true
            case .summary: summarized || part == .summary
            case .notes: notes?.isEmpty == false || part == .notes
            }
        }
    }

    private func endFinding() {
        query = ""
        isFinding = false
    }

    private func toggleFavorite(_ segmentID: Int) {
        let makeFavorite = !favorites.contains(segmentID)
        if makeFavorite { favorites.insert(segmentID) } else { favorites.remove(segmentID) }
        Task {
            do {
                try await model.library.setSegmentFavorite(makeFavorite, segmentID: segmentID, for: entryID)
            } catch {
                if makeFavorite { favorites.remove(segmentID) } else { favorites.insert(segmentID) }
                model.lastError = FailureText.message(for: error)
            }
        }
    }

    /// The transcript as the library holds it after a chat or a rename of its speakers.
    private func show(_ transcript: Transcript) {
        guard let entry = loaded else { return }
        let document = ParolaDocument(transcript: transcript, audioURL: entry.document.audioURL, manifest: entry.document.manifest)
        loaded = LoadedEntry(entry: entry.entry, document: document)
        transcriptChanged(to: transcript)
        recomputeFiltered()
    }

    private func install(_ entry: LoadedEntry) {
        loaded = entry
        title = LibraryEntryDisplay.listTitle(for: entry.entry, showsAITitle: .unlessNamed)
        transcriptChanged(to: entry.document.transcript)
    }

    private func transcriptChanged(to transcript: Transcript) {
        let spans = SpeakerTimeline.spans(of: transcript.segments)
        if spans != speakerSpans { speakerSpans = spans }
        shareTextTask?.cancel()
        shareTextTask = Task {
            let text = await Task.detached(priority: .userInitiated) { TranscriptParagraphRule.plainText(of: transcript) }.value
            guard !Task.isCancelled else { return }
            shareText = text
        }
    }

    private func recomputeFiltered(resetsPosition: Bool = false) {
        guard let transcript = loaded?.document.transcript else {
            speakers = []
            filtered = []
            transcriptIsEmpty = false
            find.segmentsChanged([], resetsPosition: resetsPosition)
            return
        }
        speakers = transcript.uniqueSpeakers
        let speaker = Self.speakerFilter(selectedSpeaker, among: speakers)
        if speaker != selectedSpeaker { selectedSpeaker = speaker }
        transcriptIsEmpty = !transcript.segments.contains { !Self.displayText($0.text).isEmpty }
        filtered = Self.visibleSegments(transcript.segments, speaker: speaker)
        find.segmentsChanged(filtered, resetsPosition: resetsPosition)
    }

    static func visibleSegments(_ segments: [TranscriptSegment], speaker: String?) -> [TranscriptSegment] {
        segments.filter { segment in
            guard !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            guard let speaker else { return true }
            return segment.speaker == speaker
        }
    }

    static func showsSpeakerLabels(speakerCount: Int) -> Bool { speakerCount >= 2 }

    /// The filter goes with its speaker, and with the chips that would clear it.
    static func speakerFilter(_ speaker: String?, among speakers: [String]) -> String? {
        showsSpeakerLabels(speakerCount: speakers.count) ? speaker.flatMap { speakers.contains($0) ? $0 : nil } : nil
    }

    static func displayText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func segmentTimecode(_ start: Double) -> String {
        ClockTime.string(start)
    }

    static func speakerLabel(for speaker: String?) -> String? {
        TranscriptParagraphRule.speakerLabel(for: speaker)
    }
}

/// The built-in prompts by what they do to a transcript. The two made for dictating code and requests are of no use on one.
private enum PromptGroup: CaseIterable {
    case often, rewrite, translate, more

    private var names: [String] {
        switch self {
        case .often: ["Action items", "Follow-up email", "Highlight key points", "Bullet points"]
        case .rewrite: ["Cleanup", "Split into paragraphs", "Concise", "Paraphrase", "Professional tone", "Casual", "Note"]
        case .translate: ["Translate to English", "Translate to Italian"]
        case .more: []
        }
    }

    var prompts: [Prompt] {
        guard self == .more else { return names.compactMap { name in Prompt.builtIns.first { $0.name == name } } }
        let placed = Set(Self.allCases.flatMap(\.names) + ["Code comment", "Assistant"])
        return Prompt.builtIns.filter { !placed.contains($0.name) }
    }
}

enum TranscriptPart: CaseIterable {
    case transcript, summary, notes

    var title: LocalizedStringResource {
        switch self {
        case .transcript: "Transcript"
        case .summary: "Summary"
        case .notes: "Notes"
        }
    }
}

private struct PartPicker: View {
    let parts: [TranscriptPart]
    @Binding var part: TranscriptPart
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Segments keep their small type at any size.
        if typeSize.isAccessibilitySize {
            Picker("Show", selection: $part) {
                ForEach(parts, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
        } else {
            PartSegments(parts: parts, part: $part)
        }
    }
}

/// SwiftUI gives every segment the same width, which cuts "Zusammenfassung" beside two others.
private struct PartSegments: UIViewRepresentable {
    let parts: [TranscriptPart]
    @Binding var part: TranscriptPart

    final class Coordinator {
        var titles: [String] = []
        var pick: (Int) -> Void = { _ in }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UISegmentedControl {
        let control = UISegmentedControl()
        control.apportionsSegmentWidthsByContent = true
        control.addAction(UIAction { [coordinator = context.coordinator] action in
            guard let control = action.sender as? UISegmentedControl else { return }
            coordinator.pick(control.selectedSegmentIndex)
        }, for: .valueChanged)
        return control
    }

    func updateUIView(_ control: UISegmentedControl, context: Context) {
        context.coordinator.pick = { index in if parts.indices.contains(index) { part = parts[index] } }
        let titles = parts.map { String(localized: $0.title) }
        if titles != context.coordinator.titles {
            context.coordinator.titles = titles
            control.removeAllSegments()
            for (index, title) in titles.enumerated() { control.insertSegment(withTitle: title, at: index, animated: false) }
        }
        control.selectedSegmentIndex = parts.firstIndex(of: part) ?? UISegmentedControl.noSegment
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UISegmentedControl, context: Context) -> CGSize? {
        let size = uiView.intrinsicContentSize
        return CGSize(width: proposal.replacingUnspecifiedDimensions(by: size).width, height: size.height)
    }
}

private struct TranscriptHeader: View {
    let entry: LibraryEntry
    let title: String
    /// The line Apple Intelligence wrote with the title.
    let summary: String?
    let labels: [String]
    let onLabels: () -> Void
    /// A take whose run over the whole audio never came to an end.
    let missesWords: Bool
    let onTranscribe: (() -> Void)?
    let transcript: Transcript
    let speakerCount: Int
    let speakers: [String]
    let showsSpeakerChips: Bool
    @Binding var selectedSpeaker: String?
    let parts: [TranscriptPart]
    @Binding var part: TranscriptPart
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            Text(title)
                .font(.title2.weight(.bold))
                .tracking(-0.3)
                .lineLimit(typeSize.isAccessibilitySize ? 6 : 3)
                .accessibilityAddTraits(.isHeader)
            if let meta {
                Text(meta)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let summary, !summary.isEmpty {
                Text(verbatim: summary)
                    .font(.subheadline)
                    .padding(.top, DS.Spacing.tight)
            }
            if !labels.isEmpty {
                Button(action: onLabels) {
                    LabelNames(names: labels)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if let deleted = entry.audioDeletedAt {
                Label(AppModel.audioDeletedNote(on: deleted), systemImage: "speaker.slash")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, DS.Spacing.tight)
            }
            if missesWords {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) { missingWordsLine }
                    VStack(alignment: .leading, spacing: 0) { missingWordsLine }
                }
                .font(.footnote)
            }
            if parts.count > 1 {
                PartPicker(parts: parts, part: $part)
                    .padding(.top, DS.Spacing.small)
            }
            if showsSpeakerChips {
                SpeakerChipRow(speakers: speakers, selection: $selectedSpeaker)
                    .padding(.top, DS.Spacing.small)
                    .padding(.horizontal, -(DS.Layout.screenMargin + DS.Spacing.small))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, DS.Spacing.small)
    }

    @ViewBuilder
    private var missingWordsLine: some View {
        Text("Part of this recording isn't transcribed.")
            .foregroundStyle(.secondary)
        if let onTranscribe {
            Button(action: onTranscribe) {
                Text("Transcribe Again")
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
    }

    private var meta: String? {
        var parts = [AppFormat.longDateAndTime(entry.createdAt)]
        if let duration = LibraryRowFormat.duration(entry.durationSeconds) { parts.append(duration) }
        if speakerCount >= 2 { parts.append(String(localized: "\(speakerCount) speakers")) }
        if let language = LanguageDisplay.name(for: entry.language) { parts.append(language) }
        // A line breaks after a dot, never before it or inside "3 speakers".
        let whole = parts.dropFirst().map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }
        return (parts.prefix(1) + whole).joined(separator: "\u{00A0}· ")
    }
}

private extension EnvironmentValues {
    @Entry var speakerSlots: [String: Int] = [:]
}

private struct SpeakerChipRow: View {
    let speakers: [String]
    @Binding var selection: String?
    @Environment(\.speakerSlots) private var slots

    var body: some View {
        FilterChipRow(
            items: speakers.map { .init(value: $0, title: $0, tint: DS.speakerColor(for: $0, slots: slots)) },
            allTitle: String(localized: "All"),
            menuTitle: "Speaker",
            margin: DS.Layout.screenMargin + DS.Spacing.small,
            selection: $selection
        )
    }
}

private struct FindBar: View {
    @Binding var query: String
    let find: TranscriptFindState
    @Binding var isPresented: Bool
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: DS.Spacing.small) {
            HStack(spacing: DS.Spacing.small) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17))
                    .foregroundStyle(.secondary)
                TextField("Find in transcript", text: $query)
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit { find.advance() }
            }
            .padding(.horizontal, DS.Spacing.regular)
            .frame(height: 40)
            .background(Capsule(style: .continuous).fill(Color(.secondarySystemFill)))

            if !query.isEmpty {
                Text(counter)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            Button { find.retreat() } label: {
                Image(systemName: "chevron.up").frame(width: 44, height: 44)
            }
            .disabled(find.matchIDs.isEmpty)
            .accessibilityLabel(Text("Previous match"))
            Button { find.advance() } label: {
                Image(systemName: "chevron.down").frame(width: 44, height: 44)
            }
            .disabled(find.matchIDs.isEmpty)
            .accessibilityLabel(Text("Next match"))
            Button("Done") {
                query = ""
                isPresented = false
            }
            .fixedSize()
        }
        .tint(DS.Color.accentInk)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .padding(.horizontal, DS.Layout.screenMargin)
        .padding(.vertical, DS.Spacing.snug)
        .onAppear { focused = true }
    }

    private var counter: String {
        find.matchIDs.isEmpty ? String(localized: "No matches") : String(localized: "\(find.currentMatchIndex + 1) of \(find.matchIDs.count)")
    }
}

/// Work on the page under it, with a way to end it.
private struct WorkCapsule<Words: View>: View {
    let stop: () -> Void
    @ViewBuilder let words: Words

    var body: some View {
        HStack(spacing: DS.Spacing.regular) {
            ProgressView().controlSize(.small)
            words.font(.subheadline).monospacedDigit()
            Button("Stop", action: stop)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(DS.Color.accentInk)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, DS.Spacing.medium)
        .padding(.vertical, DS.Spacing.regular)
        .glassEffect(.regular, in: .capsule)
    }
}

private struct TranscriptScrollView<Header: View>: View {
    let header: Header
    let segments: [TranscriptSegment]
    let isEmpty: Bool
    let offersTranscribe: Bool
    let isBusy: Bool
    /// Set while this recording's text is being made.
    let run: TranscriptionCoordinator?
    let failure: String?
    let onTranscribe: () -> Void
    let showSpeaker: Bool
    let query: String
    let matchingSet: Set<TranscriptSegment.ID>
    let targetMatchID: TranscriptSegment.ID?
    let favorites: Set<Int>
    let notes: [String: String]
    let measure: CGFloat?
    @Binding var titleVisible: Bool
    let onToggleFavorite: (Int) -> Void
    let onRenameSpeaker: (TranscriptSegment) -> Void
    let onIgnorePhrase: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                        .padding(.bottom, DS.Spacing.large)
                    if isEmpty, offersTranscribe, let run {
                        RunningText(phase: run.phase, progress: run.progress, stop: { run.cancelFileTranscription() })
                    } else if isEmpty, offersTranscribe {
                        ContentUnavailableView {
                            Label("Not transcribed", systemImage: "waveform")
                        } description: {
                            if let failure {
                                Text(failure)
                            } else {
                                Text("This recording hasn’t been transcribed yet.")
                            }
                        } actions: {
                            Button("Transcribe", action: onTranscribe)
                                .buttonStyle(.borderedProminent)
                                .disabled(isBusy)
                        }
                        .frame(maxWidth: .infinity, minHeight: 280)
                    } else if isEmpty {
                        ContentUnavailableView(
                            "No Speech Detected",
                            systemImage: "waveform.slash",
                            description: Text("Parola didn’t find any speech in this audio.")
                        )
                        .frame(maxWidth: .infinity, minHeight: 280)
                    } else {
                        LazyVStack(alignment: .leading, spacing: showSpeaker ? DS.Spacing.large : DS.Spacing.medium) {
                            ForEach(segments) { segment in
                                SegmentView(
                                    segment: segment,
                                    showSpeaker: showSpeaker,
                                    query: query,
                                    isDimmed: !query.isEmpty && !matchingSet.contains(segment.id),
                                    isCurrentMatch: !query.isEmpty && segment.id == targetMatchID,
                                    isFavorite: favorites.contains(segment.id),
                                    note: notes[String(segment.id)],
                                    onToggleFavorite: { onToggleFavorite(segment.id) },
                                    onRenameSpeaker: { onRenameSpeaker(segment) },
                                    onIgnorePhrase: { onIgnorePhrase(segment.text) }
                                )
                                .id(segment.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, DS.Layout.screenMargin + DS.Spacing.small)
                .padding(.bottom, DS.Spacing.large)
                .frame(maxWidth: measure ?? .infinity, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background { PlaybackScrollFollower(proxy: proxy) }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 56
            } action: { _, visible in
                titleVisible = visible
            }
            .onChange(of: targetMatchID) { _, id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
    }
}

private struct PlaybackScrollFollower: View {
    let proxy: ScrollViewProxy
    @Environment(PlaybackController.self) private var playback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Color.clear
            .onChange(of: playback.follow) { old, new in
                guard let id = PlaybackFollow.scrollTarget(from: old, to: new) else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
    }
}

private struct SegmentView: View {
    let segment: TranscriptSegment
    let showSpeaker: Bool
    let query: String
    let isDimmed: Bool
    let isCurrentMatch: Bool
    let isFavorite: Bool
    let note: String?
    let onToggleFavorite: () -> Void
    let onRenameSpeaker: () -> Void
    let onIgnorePhrase: () -> Void
    @Environment(PlaybackController.self) private var playback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.speakerSlots) private var slots

    var body: some View {
        let isActive = playback.isActive(segment: segment.id)
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            if showSpeaker { header(isActive: isActive) }
            text
            if let note, !note.isEmpty {
                Label { Text(verbatim: note) } icon: { Image(systemName: "note.text") }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
                .fill(isActive ? DS.Color.selectionWash : .clear)
                .padding(.horizontal, -DS.Spacing.small)
                .padding(.vertical, -DS.Spacing.tight)
                .animation(reduceMotion ? nil : DS.Motion.rowState, value: isActive)
        }
        .opacity(isDimmed ? 0.55 : 1)
        .contentShape(Rectangle())
        .contextMenu {
            if playback.hasAudio {
                Button { playback.seek(to: segment.start) } label: { Label("Play from Here", systemImage: "play") }
            }
            Button { UIPasteboard.general.string = TranscriptDetailView.displayText(segment.text) } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            Button(action: onToggleFavorite) {
                isFavorite ? Label("Unfavorite", systemImage: "star.slash") : Label("Favorite", systemImage: "star")
            }
            if showSpeaker {
                Button(action: onRenameSpeaker) { Label("Rename Speaker…", systemImage: "person.crop.circle") }
            }
            if IgnoredSegments.offersAsPhrase(segment.text) {
                Button(action: onIgnorePhrase) { Label("Ignore This Phrase…", systemImage: "eye.slash") }
            }
        } preview: {
            lifted
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(spokenLabel))
        .accessibilityValue(isFavorite ? Text("Starred") : Text(verbatim: ""))
        .accessibilityActions {
            if playback.hasAudio { Button("Play from Here") { playback.seek(to: segment.start) } }
            Button("Copy") { UIPasteboard.general.string = TranscriptDetailView.displayText(segment.text) }
            Button(isFavorite ? "Unfavorite" : "Favorite", action: onToggleFavorite)
            if showSpeaker { Button("Rename Speaker…", action: onRenameSpeaker) }
        }
    }

    private var spokenLabel: String {
        let body = TranscriptDetailView.displayText(segment.text)
        let spoken = note.map { $0.isEmpty ? body : "\(body) \(String(localized: "Note: \($0)"))" } ?? body
        guard showSpeaker, let speaker = TranscriptDetailView.speakerLabel(for: segment.speaker) else { return spoken }
        return "\(speaker), \(TranscriptDetailView.segmentTimecode(segment.start)). \(spoken)"
    }

    /// The line on a card of its own: lifted as it is, the system's rounded corners cut its first letters.
    private var lifted: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            if showSpeaker, let speaker = TranscriptDetailView.speakerLabel(for: segment.speaker) {
                Text(speaker)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DS.speakerColor(for: speaker, slots: slots))
            }
            Text(TranscriptDetailView.displayText(segment.text))
                .font(.body)
                .lineLimit(8)
        }
        .padding(DS.Spacing.medium)
        .frame(width: 320, alignment: .leading)
    }

    @ViewBuilder
    private func header(isActive: Bool) -> some View {
        HStack(spacing: DS.Spacing.small) {
            if let speaker = TranscriptDetailView.speakerLabel(for: segment.speaker) {
                Text(speaker)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DS.speakerColor(for: speaker, slots: slots))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if playback.hasAudio {
                Button { playback.seek(to: segment.start) } label: { timecode(isActive: isActive) }
                    .buttonStyle(.plain)
            } else {
                timecode(isActive: false)
            }
        }
        .padding(.vertical, -14)
    }

    private func timecode(isActive: Bool) -> some View {
        Text(TranscriptDetailView.segmentTimecode(segment.start))
            .font(.footnote.monospacedDigit())
            .foregroundStyle(isActive ? DS.Color.accentInk : Color.secondary)
            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var text: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.snug) {
            if isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(DS.Color.accentInk)
            }
            if let words = segment.words, !words.isEmpty {
                ActiveWordsView(segmentID: segment.id, words: words, query: query)
            } else {
                SegmentTextView(segment: segment, query: query, isCurrentMatch: isCurrentMatch)
            }
        }
    }
}

private struct ActiveWordsView: View {
    let segmentID: TranscriptSegment.ID
    let words: [WordTiming]
    let query: String
    @Environment(PlaybackController.self) private var playback

    var body: some View {
        Text(KaraokeText.attributed(
            words: words,
            activeWordID: playback.activeWordID(inSegment: segmentID),
            query: query
        ))
        .font(.body)
        .lineSpacing(DS.Spacing.transcriptLeading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == KaraokeText.seekScheme, let host = url.host(), let seconds = Double(host) else { return .discarded }
            playback.seek(to: seconds)
            return .handled
        })
    }
}

private struct SegmentTextView: View {
    let segment: TranscriptSegment
    let query: String
    let isCurrentMatch: Bool
    @Environment(PlaybackController.self) private var playback

    var body: some View {
        let label = Text(FindHighlight.attributed(TranscriptDetailView.displayText(segment.text), query: query, current: isCurrentMatch))
            .font(.body)
            .lineSpacing(DS.Spacing.transcriptLeading)
            .frame(maxWidth: .infinity, alignment: .leading)
        if playback.hasAudio {
            label.onTapGesture { playback.seek(to: segment.start) }
        } else {
            label
        }
    }
}

enum KaraokeText {
    static let seekScheme = "parola-seek-time"

    struct MergedWord: Identifiable, Equatable {
        let id: WordTiming.ID
        let text: String
        let start: Double
        let wordIDs: Set<WordTiming.ID>
    }

    static func attributed(words: [WordTiming], activeWordID: WordTiming.ID?, query: String) -> AttributedString {
        var result = AttributedString()
        for (index, word) in mergeElidedWords(words).enumerated() {
            if index > 0 { result.append(AttributedString(" ")) }
            var piece = AttributedString(word.text)
            piece.link = URL(string: "\(seekScheme)://\(word.start)")
            piece.underlineStyle = nil
            piece.foregroundColor = Color.primary
            if let activeWordID, word.wordIDs.contains(activeWordID) {
                piece.backgroundColor = DS.Color.nowWordWash
            } else if TranscriptFind.contains(word.text, query: query) {
                piece.backgroundColor = DS.Color.findMatch
            }
            result.append(piece)
        }
        return result
    }

    /// WhisperKit word timings split an elision into an apostrophe-leading tail ("l'altro" → ["l", "'altro"]); fold that tail back so the text reads as one word.
    nonisolated static func mergeElidedWords(_ words: [WordTiming]) -> [MergedWord] {
        var merged: [MergedWord] = []
        for word in words {
            if let last = merged.last, word.word.first == "'" || word.word.first == "\u{2019}" {
                merged[merged.count - 1] = MergedWord(
                    id: last.id,
                    text: last.text + word.word,
                    start: last.start,
                    wordIDs: last.wordIDs.union([word.id])
                )
            } else {
                merged.append(MergedWord(id: word.id, text: word.word, start: word.start, wordIDs: [word.id]))
            }
        }
        return merged
    }
}
