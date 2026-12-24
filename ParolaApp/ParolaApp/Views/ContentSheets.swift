import SwiftUI
import ParolaCore

struct ContentSheetsModifier: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var confirmingRecoveryDiscard = false

    func body(content: Content) -> some View {
        @Bindable var model = model
        @Bindable var burn = model.burn
        @Bindable var peopleController = model.peopleController
        @Bindable var eventLinker = model.calendarMeetings.eventLinker
        @Bindable var reminders = model.delivery.reminders
        return content
            .sheet(isPresented: $model.youtubeSheetOpen) { YouTubeURLSheet() }
            .sheet(item: $model.conversationDraft) { _ in MultiTrackSheet() }
            .sheet(item: $model.duplicateImport) { pending in
                DuplicateImportSheet(pending: pending)
            }
            .sheet(item: Binding(
                get: { model.readAloud.voicePrompt.flatMap { $0.origin == .main ? $0 : nil } },
                set: { if $0 == nil { model.dismissVoicePrompt() } }
            )) { prompt in
                ReadAloudVoiceSheet(prompt: prompt)
            }
            .sheet(item: $model.promptOutput) { output in
                PromptOutputSheet(output: output)
            }
            .sheet(isPresented: $model.showingSpeakersSheet) {
                if let transcript = model.transcript {
                    SpeakersSheet(transcript: transcript)
                }
            }
            .sheet(isPresented: $model.showingRelabelSheet) { DetectSpeakersAgainSheet() }
            .sheet(isPresented: $model.showingTranscribeAgainLanguages, onDismiss: { model.finishTranscribeAgainLanguageSheet() }) {
                TranscribeAgainLanguageSheet()
            }
            .sheet(item: $model.editingSegmentNote) { target in
                SegmentNoteSheet(target: target)
            }
            .sheet(isPresented: $peopleController.showingPeopleSheet) { ManagePeopleSheet() }
            .sheet(isPresented: $model.exportSheetOpen) { ExportSheet() }
            .sheet(item: $eventLinker.ask) { _ in CalendarEventSheet() }
            .sheet(item: $reminders.ask) { AddToRemindersSheet(opened: $0) }
            .sheet(isPresented: $burn.burnSheetOpen) { BurnStyleSheet() }
            .audioRetentionSheet(model.audioRemoval, inSettings: false, isHeldBack: model.pendingRecovery != nil)
            .sheet(item: $model.entryTrims.sheet) { request in
                TrimSheet(request: request)
            }
            .alert(
                AppModel.restoreOriginalTitle(),
                isPresented: Binding(
                    get: { model.entryTrims.restoreAsk != nil },
                    set: { if !$0 { model.entryTrims.restoreAsk = nil } }
                ),
                presenting: model.entryTrims.restoreAsk
            ) { _ in
                Button("Cancel", role: .cancel) { model.entryTrims.restoreAsk = nil }
                    .axLeaf("Alert.Button.RestoreOriginalCancel")
                Button("Restore Original") { model.confirmRestoreOriginal() }
                    .axLeaf("Alert.Button.RestoreOriginalConfirm")
            } message: { ask in
                Text(verbatim: AppModel.restoreOriginalMessage(title: ask.title))
            }
            .sheet(item: $model.newFolderPrompt) { prompt in
                NewFolderSheet(prompt: prompt)
            }
            .sheet(item: $model.folderEditor) { prompt in
                FolderEditSheet(folderID: prompt.id)
            }
            .alert(
                recoveryTitle,
                isPresented: recoveryBinding,
                presenting: model.pendingRecovery
            ) { checkpoint in
                Button(RecoveryPromptCopy.accept(checkpoint)) { model.acceptPendingRecovery() }
                    .axLeaf("Recovery.Button.Accept")
                Button(RecoveryPromptCopy.decline(checkpoint), role: .cancel) { model.declinePendingRecovery() }
                    .axLeaf("Recovery.Button.Decline")
                if checkpoint.isTake {
                    Button("Discard…", role: .destructive) { confirmingRecoveryDiscard = true }
                        .axLeaf("Recovery.Button.Discard")
                }
            } message: { checkpoint in
                Text(verbatim: RecoveryPromptCopy.message(checkpoint))
            }
            .alert(
                retranscribeTitle,
                isPresented: Binding(
                    get: { model.pendingRetranscribe != nil },
                    set: { if !$0 { model.pendingRetranscribe = nil } }
                ),
                presenting: model.pendingRetranscribe
            ) { _ in
                Button("Cancel", role: .cancel) { model.pendingRetranscribe = nil }
                    .axLeaf("Alert.Button.RetranscribeCancel")
                Button("Transcribe Again") { model.confirmTranscribeAgain() }
                    .axLeaf("Alert.Button.RetranscribeConfirm")
            } message: { ask in
                Text(verbatim: Self.retranscribeMessage(for: ask))
            }
            .alert("Ignore this phrase?", isPresented: Binding(get: { model.ruleLists.ignoredPhraseDraft != nil }, set: { _ in })) {
                TextField("Phrase", text: Binding(
                    get: { model.ruleLists.ignoredPhraseDraft?.text ?? "" },
                    set: { model.ruleLists.ignoredPhraseDraft?.text = $0 }
                ))
                .axLeaf("IgnorePhrase.TextField.Phrase")
                Button("Cancel", role: .cancel) { model.ruleLists.cancelIgnoredPhrase() }
                    .axLeaf("IgnorePhrase.Button.Cancel")
                Button("Ignore Phrase") { model.ruleLists.confirmIgnoredPhrase() }
                    .disabled(model.ruleLists.ignoredPhraseDraft?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    .axLeaf("IgnorePhrase.Button.Confirm")
            } message: {
                Text("New transcripts will leave out any line that says only this. This transcript stays as it is.")
            }
            .alert(
                Self.audioDeletionTitle(for: model.pendingAudioDeletion),
                isPresented: Binding(
                    get: { model.pendingAudioDeletion != nil },
                    set: { if !$0 { model.pendingAudioDeletion = nil } }
                ),
                presenting: model.pendingAudioDeletion
            ) { _ in
                Button("Cancel", role: .cancel) { model.pendingAudioDeletion = nil }
                    .keyboardShortcut(.defaultAction)
                    .axLeaf("Alert.Button.DeleteAudioCancel")
                Button("Delete Audio", role: .destructive) { model.confirmDeleteAudio() }
                    .axLeaf("Alert.Button.DeleteAudioConfirm")
            } message: { _ in
                Text(verbatim: Self.audioDeletionMessage())
            }
            .alert("Discard this recording?", isPresented: $confirmingRecoveryDiscard) {
                // Return keeps the take: only a deliberate click deletes it.
                Button("Cancel", role: .cancel) {}
                    .keyboardShortcut(.defaultAction)
                    .axLeaf("Recovery.Button.KeepOffer")
                Button("Discard", role: .destructive) { model.discardPendingRecovery() }
                    .axLeaf("Recovery.Button.ConfirmDiscard")
            } message: {
                Text("It won't be saved to your library, and this can't be undone.")
            }
            .whatsNewSheet()
    }

    private var recoveryTitle: String {
        switch model.pendingRecovery?.kind {
        case .recording, .micTrack, .livePass: String(localized: "Restore recovered recording?")
        case .fileTranscription: String(localized: "Transcribe \(model.pendingRecovery?.sourceName ?? "the file") again?")
        case nil: ""
        }
    }

    static func audioDeletionTitle(for ask: AudioDeletionAsk?) -> String {
        guard let ask else { return "" }
        return String(localized: "Delete the audio of “\(ask.title)”?")
    }

    nonisolated static func audioDeletionMessage(bundle: Bundle = .main) -> String {
        String(localized: "The audio file is deleted from your library, with its video if it has one, and can't be brought back. The transcript stays, but it can't be played or transcribed again.", bundle: bundle)
    }

    private var retranscribeTitle: String {
        guard let ask = model.pendingRetranscribe else { return "" }
        return String(localized: "Transcribe again with \(ask.choiceLabel)?")
    }

    nonisolated static func keptNote(bundle: Bundle = .main) -> String {
        String(localized: "The current transcript is kept, so you can compare the two afterwards and keep either one.", bundle: bundle)
    }

    nonisolated static func fromTracksNote(bundle: Bundle = .main) -> String {
        String(localized: "It was made from one file per speaker. This run reads the mixed audio, so the speaker names from those files aren't kept.", bundle: bundle)
    }

    static func retranscribeMessage(for ask: RetranscribeAsk) -> String {
        var message = String(
            localized: "The transcript will be replaced. Its summary, chapters, action items, favorites, segment notes, translation, chat and speaker assignments will be removed. If Generate an AI title and summary is on, a new AI title is written."
        )
        message += "\n\n" + keptNote()
        if ask.fromTracks { message += "\n\n" + fromTracksNote() }
        if let service = ask.service {
            message += "\n\n" + service.audioDestinationLine
        }
        guard let substitute = ask.substituteModelLabel else { return message }
        let fallback = String(localized: "This transcript's own model isn't available, so Parola will run \(substitute).")
        return message + "\n\n" + fallback
    }

    // Every answer is a button of its own; a prompt closed without one stays on offer and deletes nothing. It waits out a take.
    private var recoveryBinding: Binding<Bool> {
        Binding(
            get: { model.pendingRecovery != nil && !confirmingRecoveryDiscard && !model.recordingActive },
            set: { _ in }
        )
    }
}

extension View {
    func contentSheets() -> some View {
        modifier(ContentSheetsModifier())
    }
}

/// Each button of the recovery prompt says what it does, so the message only has to say what happened.
enum RecoveryPromptCopy {
    nonisolated static func accept(_ checkpoint: RecoveryCheckpoint, bundle: Bundle = .main) -> String {
        switch checkpoint.kind {
        case .recording, .micTrack, .livePass: String(localized: "Open Recording", bundle: bundle)
        case .fileTranscription: String(localized: "Transcribe", bundle: bundle)
        }
    }

    nonisolated static func decline(_ checkpoint: RecoveryCheckpoint, bundle: Bundle = .main) -> String {
        switch checkpoint.kind {
        case .recording, .micTrack, .livePass: String(localized: "Save to Library", bundle: bundle)
        case .fileTranscription where checkpoint.isTake: String(localized: "Save Without Transcript", bundle: bundle)
        case .fileTranscription: String(localized: "Not Now", bundle: bundle)
        }
    }

    nonisolated static func message(_ checkpoint: RecoveryCheckpoint, bundle: Bundle = .main) -> String {
        switch checkpoint.kind {
        case .recording, .micTrack, .livePass:
            return String(localized: "Parola quit while recording.", bundle: bundle)
        case .fileTranscription:
            let name = checkpoint.sourceName
                ?? (checkpoint.isTake ? String(localized: "this recording", bundle: bundle) : String(localized: "this file", bundle: bundle))
            return String(localized: "Parola quit while transcribing \(name).", bundle: bundle)
        }
    }
}
