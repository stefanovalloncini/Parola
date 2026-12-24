import SwiftUI
import ParolaCore

struct EmptyTranscriptPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.transcriptTextStep) private var textStep

    var body: some View {
        VStack(spacing: 0) {
            TranscriptTitleHeading()
                .frame(maxWidth: DS.Layout.readingColumn(textStep), alignment: .leading)
                .padding(.horizontal, DS.Spacing.large)
                .frame(maxWidth: .infinity)
            state
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(DS.Palette.page)
        .headerBandPage()
    }

    @ViewBuilder
    private var state: some View {
        if model.transcriptIsUntranscribed, let entry = model.selectedEntryID.flatMap({ model.libraryEntry(id: $0) }),
           !AppModel.hasStoredAudio(entry) {
            EmptyStateView(
                systemImage: "waveform.slash",
                title: "No Audio",
                message: entry.takeNotes.isEmpty
                    ? "This recording has no audio, so there is nothing to transcribe."
                    : "This recording has no audio, so there is nothing to transcribe. What you wrote is in the Notes tab."
            )
        } else if model.transcriptIsUntranscribed, model.openTakeIsNotSaved {
            EmptyStateView(
                systemImage: "externaldrive.badge.exclamationmark",
                title: "Not Saved",
                message: "Parola couldn't save this recording to your library. It's kept, and Parola offers it again the next time it opens."
            )
        } else if model.transcriptIsUntranscribed {
            EmptyStateView(
                systemImage: "waveform",
                title: "Not Transcribed",
                message: model.selectedEntryID == nil
                    ? "This recording hasn't been transcribed yet."
                    : "This recording is in your library, but it hasn't been transcribed yet."
            ) {
                let variants = model.transcribeAgainModels
                let canRun = model.canRetranscribeSelectedEntry && model.retranscribeRequest == nil
                VStack(spacing: DS.Spacing.small) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: DS.Spacing.small) {
                            modelMenu(variants: variants, canRun: canRun)
                            languageMenu(variants: variants, canRun: canRun)
                        }
                        VStack(spacing: DS.Spacing.small) {
                            modelMenu(variants: variants, canRun: canRun)
                            languageMenu(variants: variants, canRun: canRun)
                        }
                    }
                    Button("Transcribe") { model.transcribeLoadedEntryWithPick() }
                        .buttonStyle(DSPillButtonStyle(kind: .primary))
                        .disabled(!canRun)
                        .axLeaf("Transcript.Button.Transcribe")
                }
            }
        } else {
            EmptyStateView(
                systemImage: "waveform.slash",
                title: "No Speech Detected",
                message: "Parola didn't find any speech in this audio."
            )
        }
    }

    private func modelMenu(variants: [ModelVariant], canRun: Bool) -> some View {
        Menu(AppModel.modelLabel(model.firstTranscribeModel)) {
            TranscribeAgainModelChoices(model: model, variants: variants, firstRun: true)
        }
        .menuStyle(.button)
        .fixedSize()
        .disabled(!canRun)
        .axLeaf("Transcript.Menu.Model")
    }

    private func languageMenu(variants: [ModelVariant], canRun: Bool) -> some View {
        Menu(LanguageDisplay.name(for: model.firstTranscribeLanguage) ?? String(localized: "Auto")) {
            TranscribeAgainLanguageChoices(model: model, variants: variants, firstRun: true)
        }
        .menuStyle(.button)
        .fixedSize()
        .disabled(!canRun)
        .axLeaf("Transcript.Menu.Language")
    }
}
