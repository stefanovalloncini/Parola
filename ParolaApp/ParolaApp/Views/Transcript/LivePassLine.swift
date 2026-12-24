import SwiftUI
import ParolaCore

/// The quiet line under a take's title while its full transcription waits or runs: Stop keeps the live transcript, and a failure offers Transcribe Again. With neither, it says that the words are the live text.
struct LivePassLine: View {
    let entryID: LibraryEntry.ID
    @Environment(AppModel.self) private var model

    var body: some View {
        if let state = model.livePassStates[entryID] {
            HStack(spacing: DS.Spacing.small) {
                Text(verbatim: Self.text(for: state))
                    .font(DS.Font.secondary)
                    .monospacedDigit()
                    .foregroundStyle(DS.Color.secondaryText)
                Group {
                    switch state {
                    case .failed:
                        Button("Transcribe Again") { model.transcribeFromPassLine() }
                    case .waiting, .running, .checkingSignOffs, .checkingLanguages:
                        Button("Stop") { model.dropLivePass(for: entryID) }
                    }
                }
                .buttonStyle(FilterChipStyle(showsChevron: false))
                .fixedSize()
                .padding(.vertical, -DS.Spacing.tight)
            }
            .padding(.bottom, DS.Spacing.small)
            .axLeaf("Transcript.Label.LivePass")
        } else if model.showsLiveTextLine(for: entryID) {
            HStack(spacing: DS.Spacing.small) {
                Text("This is the live text from the recording.")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                if model.canTranscribeLiveText(of: entryID) {
                    Button("Transcribe") { model.transcribeFromPassLine() }
                        .buttonStyle(FilterChipStyle(showsChevron: false))
                        .fixedSize()
                        .padding(.vertical, -DS.Spacing.tight)
                        .help("Runs the full transcription on this recording's audio")
                        .axLeaf("Transcript.Button.TranscribeLiveText")
                }
            }
            .padding(.bottom, DS.Spacing.small)
            .axLeaf("Transcript.Label.LiveText")
        }
    }

    nonisolated static func text(for state: LivePassState, bundle: Bundle = .main) -> String {
        switch state {
        case .waiting:
            return String(localized: "Full transcription starts after the recording.", bundle: bundle)
        case .running(let fraction):
            let progress = fraction.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "…"
            return String(localized: "Full transcription in progress · \(progress)", bundle: bundle)
        case .checkingSignOffs(let fraction):
            guard let fraction else { return String(localized: "Checking the endings…", bundle: bundle) }
            let progress = fraction.formatted(.percent.precision(.fractionLength(0)))
            return String(localized: "Checking the endings… · \(progress)", bundle: bundle)
        case .checkingLanguages(let fraction):
            guard let fraction else { return String(localized: "Checking for other languages…", bundle: bundle) }
            let progress = fraction.formatted(.percent.precision(.fractionLength(0)))
            return String(localized: "Checking for other languages… · \(progress)", bundle: bundle)
        case .failed:
            return String(localized: "Full transcription failed. The live transcript is kept.", bundle: bundle)
        }
    }
}

extension AppModel {
    /// Not while the entry's full transcription is about to start, or its audio runs again.
    func showsLiveTextLine(for entryID: LibraryEntry.ID) -> Bool {
        libraryEntry(id: entryID)?.holdsLiveText == true && recordedTake?.startsLivePass != true
            && retranscribeRequest?.entryID != entryID
    }

    /// A microphone track still waiting to be added would be missing from the new words.
    func canTranscribeLiveText(of entryID: LibraryEntry.ID) -> Bool {
        libraryEntry(id: entryID).map(Self.hasStoredAudio) == true && micTrackRecords[entryID] == nil
    }

    /// The line's button runs the entry's own audio again on the model Parola is set to. Live text somebody changed, or made a summary or a chat from, is replaced only once they say so.
    func transcribeFromPassLine() {
        guard let entryID = selectedEntryID else { return }
        let modelName = settings.selectedModel
        let language = settings.selectedLanguage
        Task { [weak self] in
            guard let self else { return }
            let saved = await flushPendingTranscriptSave()
            let untouched = (try? await library.untouchedLiveText(of: entryID)) ?? nil
            guard selectedEntryID == entryID, let transcript else { return }
            guard saved, untouched != nil, lossesOfKeepingPrevious(transcript).isEmpty else {
                pendingRetranscribe = RetranscribeAsk(
                    modelName: modelName, language: language, choiceLabel: Self.modelLabel(modelName), substituteModelLabel: nil
                )
                return
            }
            livePassStates[entryID] = nil
            retranscribeCurrentEntry(model: modelName, language: language)
        }
    }
}
