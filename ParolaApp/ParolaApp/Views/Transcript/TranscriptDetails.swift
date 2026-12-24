import SwiftUI
import ParolaCore

/// What the inspector counts from the open transcript, off the main actor; Details and Insights both read it.
struct TranscriptFacts {
    var text = TranscriptTextStats()
    /// The `transcriptTextVersion` that `text` counts, so an edit that leaves the text alone reuses it.
    var textVersion: Int?
    var speakers: [SpeakerStats] = []
    var confidenceAverage: Double?
    var lowConfidence: [TranscriptSegment] = []
    var lowConfidenceAverages: [TranscriptSegment.ID: Double] = [:]
    var speechRate: [SpeechRateBin] = []
    var timingCaveat: TranscriptTimingCaveat?

    /// Mirrors what each Insights section draws, so an empty disclosure never shows.
    var hasInsights: Bool {
        !speakers.isEmpty || confidenceAverage != nil || speechRate.count >= 2 || !text.topWords.isEmpty
    }

    /// `knownText` is the text count of an unchanged text: only timing, speakers and confidence need a fresh pass.
    nonisolated static func derive(transcript: Transcript, textVersion: Int?, knownText: TranscriptTextStats?) throws -> TranscriptFacts {
        let text: TranscriptTextStats
        if let knownText, knownText.segmentWordCounts.count == transcript.segments.count {
            text = knownText
        } else {
            text = try TranscriptTextStats.compute(
                segments: transcript.segments,
                stopWords: WordFrequency.stopWords(for: transcript.language),
                topWordLimit: WordFrequencySection.limit
            )
        }
        try Task.checkCancellation()
        let lows = SegmentConfidence.lowConfidence(segments: transcript.segments)
        return TranscriptFacts(
            text: text,
            textVersion: textVersion,
            speakers: SpeakerStats.compute(for: transcript),
            confidenceAverage: SegmentConfidence.transcriptAverage(for: transcript),
            lowConfidence: lows,
            lowConfidenceAverages: Dictionary(
                lows.compactMap { segment in SegmentConfidence.average(for: segment).map { (segment.id, $0) } },
                uniquingKeysWith: { first, _ in first }
            ),
            speechRate: SpeechRateSeries.compute(segments: transcript.segments, wordCounts: text.segmentWordCounts, binSeconds: 30),
            timingCaveat: transcript.timingCaveat
        )
    }
}

/// The reference rows, as one list: the entry's properties, how it was transcribed, and the actions that redo either.
struct TranscriptDetails: View {
    let facts: TranscriptFacts

    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var audioTracks: [AudioTrackInfo] = []

    private var entry: LibraryEntry? {
        guard let id = model.selectedEntryID else { return nil }
        return model.libraryEntry(id: id)
    }

    var body: some View {
        // Built once per pass: the two menu rows below both read it.
        let variants = model.transcribeAgainModels
        return InspectorRows {
            entryRows
            transcriptionRows(variants: variants)
            countRows
            actions
        }
        .onChange(of: model.cardMetadataNoteOnScreen) { _, note in
            if let note { AccessibilityNotification.Announcement(note.text).post() }
        }
        .task(id: model.sourceFileURL) { audioTracks = await model.audioTracksOfOpenEntry() }
    }

    @ViewBuilder
    private var entryRows: some View {
        InfoRow(label: "Audio duration", value: durationLabel, numeric: true)
        InfoRow(label: "Created", value: dateLabel(entry?.createdAt))
        InfoRow(label: "Updated", value: dateLabel(entry?.updatedAt))
        if let entry {
            InfoMenuRow(
                label: "Folder",
                value: model.folderPathName(of: entry) ?? String(localized: "None"),
                help: model.folderPathName(of: entry),
                isEnabled: true,
                leaf: "Info.Menu.Folder"
            ) {
                EntryFolderMenuItems(model: model, entries: [entry])
            }
            if let source = TranscriptTitleBlock.source(entry.sourceLink) {
                sourceRow(source, entryID: entry.id)
            }
            InfoRow(label: "File name", value: LibraryEntryDisplay.fileName(of: entry), wraps: true)
        }
        InfoRow(label: "AI title", value: entry?.aiTitle, wraps: true)
        InfoRow(label: "AI summary", value: entry?.shortSummary, wraps: true)
        if let deleted = entry?.audioDeletedAt {
            InfoRow(label: "Audio", value: String(localized: "Deleted on \(AppFormat.day(deleted))"))
        }
        if let entry, let due = model.audioRemoval.audioRemovalDue(of: entry.id, transcript: model.transcript) {
            VStack(alignment: .leading, spacing: 0) {
                InfoRow(label: "Audio", value: String(localized: "Will be deleted on \(AppFormat.dateAndTime(due))"), wraps: true)
                Button("Keep Audio") { model.audioRemoval.setKeepsAudio(true, for: [entry.id]) }
                    .sheetButton()
                    .controlSize(.small)
                    .help("Keeps this transcript's audio, so it can still be played and transcribed again")
                    .axLeaf("Info.Button.KeepAudio")
                    .padding(.horizontal, DS.Spacing.regular)
                    .padding(.bottom, DS.Spacing.small)
            }
        }
    }

    @ViewBuilder
    private func transcriptionRows(variants: [ModelVariant]) -> some View {
        languageRow(variants: variants)
        if let modelName = model.transcript?.modelName {
            modelRow(current: modelName, variants: variants)
        }
        if !audioTracks.isEmpty {
            audioTrackRow
        }
        if speakerCount > 0, let speakerModel = model.transcript?.speakerModelName {
            InfoRow(label: "Speaker model", value: AppModel.speakerModelLabel(speakerModel))
        }
        if let caveat = facts.timingCaveat {
            InfoRow(label: "Timing", value: Self.timingLabel(caveat))
        }
        InfoRow(
            label: "Transcribed in", value: transcribedIn(brief: true), spokenValue: transcribedIn(brief: false),
            numeric: true, wraps: true
        )
        if let translation = model.transcript?.translation {
            translationRow(translation)
        }
    }

    @ViewBuilder
    private var countRows: some View {
        InfoRow(label: "Characters", value: AppFormat.integer(facts.text.charCount), numeric: true)
        InfoRow(label: "Words", value: AppFormat.integer(facts.text.wordCount), numeric: true)
        InfoRow(label: "Sentences", value: AppFormat.integer(facts.text.sentenceCount), numeric: true)
        InfoRow(label: "Reading time", value: readingTimeLabel, numeric: true)
        if speakerCount > 0 {
            InfoRow(label: "Speakers", value: AppFormat.integer(speakerCount), numeric: true)
        }
        if facts.text.fillerCount > 0 {
            InfoRow(label: "Filler words", value: AppFormat.integer(facts.text.fillerCount), numeric: true)
        }
        if !model.favoriteSegmentIDs.isEmpty {
            InfoRow(label: "Favorites", value: AppFormat.integer(model.favoriteSegmentIDs.count), numeric: true)
        }
    }

    /// What redoes the facts above, with what the last try came to.
    private var actions: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            if model.features.isEnabled(.ai), model.transcript != nil, entry != nil {
                regenerateButton
                if let note = model.cardMetadataNoteOnScreen {
                    cardMetadataNote(note)
                } else if let failure = model.cardFailureOnScreen {
                    Text(failure)
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .axLeaf("Info.Text.CardFailure")
                }
            }
            Button(model.transcribeAgainTitle) { model.askToTranscribeAgain() }
                .sheetButton()
                .controlSize(.small)
                .disabled(!model.canTranscribeAgain)
                .help(model.retranscribeUnavailableReason ?? String(localized: "Runs the same model and language again, with your current Settings"))
                .axLeaf("Info.Button.TranscribeAgain")
        }
        .inspectorRow(vertical: DS.Spacing.small)
    }

    static func timingLabel(_ caveat: TranscriptTimingCaveat, bundle: Bundle = .main) -> String {
        switch caveat {
        case .segmentsOnly: return String(localized: "Per segment", bundle: bundle)
        case .approximate: return String(localized: "Approximate", bundle: bundle)
        }
    }

    private var regenerateButton: some View {
        let writing = model.isWritingCardMetadata
        return Button { model.regenerateCardMetadata() } label: {
            HStack(spacing: DS.Spacing.tight) {
                if writing { ProgressView().controlSize(.small).accessibilityHidden(true) }
                Text("Regenerate Title and Summary")
            }
        }
        .sheetButton()
        .controlSize(.small)
        .disabled(writing)
        .accessibilityValue(writing ? Text("In progress") : Text(verbatim: ""))
        .axLeaf("Info.Button.RegenerateCardMetadata")
    }

    @ViewBuilder
    private func cardMetadataNote(_ note: AppModel.CardMetadataNote) -> some View {
        switch note.tone {
        case .problem:
            AIStatusNote(message: note.text, kind: .failure)
        case .info:
            Text(note.text)
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The site a link transcription came from; the menu opens the page or copies its address.
    private func sourceRow(_ source: (host: String, url: URL), entryID: LibraryEntry.ID) -> some View {
        InfoMenuRow(
            label: "Source",
            value: source.host,
            help: source.url.absoluteString,
            isEnabled: true,
            leaf: "Info.Menu.Source"
        ) {
            Button("Open Link") { openURL(source.url) }
            Button("Copy Link") { model.copySourceLink(of: entryID) }
        }
    }

    private func languageRow(variants: [ModelVariant]) -> some View {
        InfoMenuRow(
            label: "Language",
            value: languageLabel,
            help: model.retranscribeUnavailableReason,
            isEnabled: menusAreOpen,
            leaf: "Info.Menu.Language"
        ) {
            TranscribeAgainLanguageChoices(model: model, variants: variants)
        }
    }

    private func modelRow(current: String, variants: [ModelVariant]) -> some View {
        InfoMenuRow(
            label: "Model",
            value: AppModel.modelLabel(current),
            help: model.retranscribeUnavailableReason,
            isEnabled: menusAreOpen,
            leaf: "Info.Menu.Model"
        ) {
            TranscribeAgainModelChoices(model: model, variants: variants)
        }
    }

    /// Shown only for a file with several audio tracks; picking one transcribes that track again.
    private var audioTrackRow: some View {
        InfoMenuRow(
            label: "Audio track",
            value: model.audioTrackValue(among: audioTracks),
            help: model.retranscribeUnavailableReason,
            isEnabled: menusAreOpen,
            leaf: "Info.Menu.AudioTrack"
        ) {
            TranscribeAgainAudioTrackChoices(model: model, tracks: audioTracks)
        }
    }

    /// The language it was translated to; the menu translates it again or drops it, as Transcript ▸ Translate To does.
    private func translationRow(_ translation: TranscriptTranslation) -> some View {
        InfoMenuRow(
            label: "Translated to",
            value: LanguageDisplay.name(for: translation.targetLanguage) ?? translation.targetLanguage,
            help: model.translationBusyReason,
            isEnabled: model.canTranslateTranscript,
            leaf: "Info.Menu.Translation"
        ) {
            ForEach(TranslationTargets.offered(by: model), id: \.code) { target in
                Button(target.name) { Task { await model.translateTranscript(to: target.code) } }
            }
            Divider()
            Button("Remove Translation") { Task { await model.removeTranslation() } }
        }
    }

    private var menusAreOpen: Bool {
        model.canRetranscribeSelectedEntry && model.retranscribeRequest == nil
    }

    private var languageLabel: String {
        LanguageDisplay.name(for: model.transcript?.language) ?? String(localized: "Auto")
    }

    private var durationLabel: String? {
        model.transcript?.durationSeconds.map { Timecode.format($0.rounded()) }
    }

    /// Nil for everything that never ran through a file transcription, and for entries made before it was measured.
    private func transcribedIn(brief: Bool) -> String? {
        guard let seconds = model.transcript?.transcriptionSeconds ?? entry?.transcriptionSeconds else { return nil }
        return StatisticsCopy.transcribedIn(
            seconds: seconds,
            audioSeconds: model.transcript?.durationSeconds ?? entry?.durationSeconds,
            brief: brief
        )
    }

    private func dateLabel(_ date: Date?) -> String? {
        date.map { AppFormat.dateAndTime($0) }
    }

    private var speakerCount: Int {
        model.peopleController.transcriptSpeakers.count
    }

    private var readingTimeLabel: String? {
        let minutes = ReadingTime.minutes(forWordCount: facts.text.wordCount)
        guard minutes > 0 else { return nil }
        return ReadingTime.label(forMinutes: minutes)
    }
}

/// What the numbers say about the talk: who spoke how much, how sure the model was, how fast, which words.
struct TranscriptInsights: View {
    let facts: TranscriptFacts

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.large) {
            SpeakerStatsSection(stats: facts.speakers)
            ConfidenceSection(overall: facts.confidenceAverage, lows: facts.lowConfidence, averages: facts.lowConfidenceAverages)
            SpeechRateSection(bins: facts.speechRate)
            WordFrequencySection(entries: facts.text.topWords)
        }
    }
}

/// An InfoRow whose value is a menu: picking another one runs the entry's audio again.
struct InfoMenuRow<Content: View>: View {
    let label: LocalizedStringKey
    let value: String
    let help: String?
    let isEnabled: Bool
    let leaf: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: DS.Spacing.small) {
            Text(label)
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .fixedSize()
            Spacer(minLength: DS.Spacing.small)
            // Not fixed: a long folder path or model name shortens instead of pushing the row out of the column.
            Menu(value) { content.menuIcons() }
                .menuStyle(.button)
                .controlSize(.small)
                .tint(DS.Color.accentInk)
                .disabled(!isEnabled)
                .help(help ?? "")
                .axLeaf(leaf)
        }
        .inspectorRow(vertical: DS.Spacing.tight)
    }
}

struct InfoRow: View {
    let label: LocalizedStringKey
    let value: String?
    /// The value in full words, for the tooltip and VoiceOver, when the row shows it shortened.
    var spokenValue: String? = nil
    /// Counts, timecodes and sizes take tabular digits so the column of values lines up; names do not.
    var numeric: Bool = false
    /// For the one value that carries two facts: the inspector column is too narrow to truncate it honestly.
    var wraps: Bool = false

    var body: some View {
        // A fact the document does not carry is left out: an em dash reads as a placeholder nobody designed.
        if let value, !value.isEmpty {
            HStack(spacing: DS.Spacing.small) {
                Text(label)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                Spacer()
                Text(value)
                    .font(numeric ? DS.Font.bodyDigits : DS.Font.body)
                    .foregroundStyle(DS.Color.primaryText)
                    .lineLimit(wraps ? 2 : 1)
                    .multilineTextAlignment(.trailing)
                    .truncationMode(wraps ? .tail : .middle)
                    .fixedSize(horizontal: false, vertical: wraps)
            }
            .inspectorRow()
            .modifier(SpokenInFull(label: label, value: spokenValue))
        }
    }
}

private struct SpokenInFull: ViewModifier {
    let label: LocalizedStringKey
    let value: String?

    func body(content: Content) -> some View {
        if let value {
            content
                .contentShape(Rectangle())
                .help(value)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(label))
                .accessibilityValue(value)
        } else {
            content
        }
    }
}

