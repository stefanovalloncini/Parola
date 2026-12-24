import Foundation
import ParolaCore

enum SpeakerRelabelState: Equatable {
    case idle
    case running
    case failed(String)
}

extension AppModel {
    typealias SpeakerRelabeler = @Sendable (Transcript, URL, Int?) async throws -> Transcript

    var isDetectingSpeakers: Bool { relabelState == .running }

    /// The loaded transcript has its audio and nothing else is running on it.
    var canDetectSpeakersAgain: Bool {
        guard mainTranscriptCommandsEnabled, let transcript, !transcript.segments.isEmpty else { return false }
        return !transcriptIsUntranscribed && canRetranscribeSelectedEntry
            && !takeIsRunning && !transcriptionRunIsActive && !isDetectingSpeakers && !selectedEntryIsSwapping
    }

    private var transcriptionRunIsActive: Bool {
        if retranscribeRequest != nil || batchIsRunning { return true }
        switch phase {
        case .idle, .ready, .failed: return false
        default: return true
        }
    }

    /// Today's count when the transcript has labels and it fits the picker; nil reads as Auto.
    var detectSpeakersPrefilledCount: Int? {
        guard let count = transcript?.uniqueSpeakers.count, (2...8).contains(count) else { return nil }
        return count
    }

    /// "Again" is for a transcript whose voices were told apart before.
    var hasDetectedSpeakers: Bool { !peopleController.transcriptSpeakers.isEmpty }

    /// A voice note is nearly always one person; a lecture or a talk across a table runs longer.
    nonisolated static let voiceNoteSeconds: Double = 180

    /// Whether the column offers to tell the voices apart: a transcript with its audio where nobody has yet, and no run on it that will. The sheet, once open, keeps the offer behind it.
    var offersSpeakerDetection: Bool {
        guard !hasDetectedSpeakers, let entry = selectedEntryID.flatMap({ libraryEntry(id: $0) }), entry.category != .dictation,
              showingRelabelSheet || canDetectSpeakersAgain, [nil, .failed].contains(livePassStates[entry.id]) else { return false }
        guard entry.manifest.source == .microphone, entry.category == .transcription else { return true }
        return (transcript?.durationSeconds ?? 0) >= Self.voiceNoteSeconds
    }

    var detectSpeakersClearsNames: Bool { !peopleController.speakerAssignments.isEmpty }

    /// Gone once any segment has a speaker, from Detect Speakers Again or by hand.
    var speakersSkippedNotice: String? {
        guard let transcript, let skipped = transcript.speakersSkipped, transcript.uniqueSpeakers.isEmpty else { return nil }
        if skipped == .failed {
            return String(localized: "Speaker detection failed, so this transcript has no speakers. To try again, choose Transcript › Detect Speakers.")
        }
        return String(localized: "Speaker detection took too long, so this transcript has no speakers. To try again, choose Transcript › Detect Speakers.")
    }

    func openDetectSpeakersAgain() {
        guard canDetectSpeakersAgain else { return }
        relabelState = .idle
        showingRelabelSheet = true
    }

    func closeDetectSpeakersAgain() {
        cancelDetectingSpeakers()
        showingRelabelSheet = false
    }

    func detectSpeakersAgain(count: Int?) {
        guard canDetectSpeakersAgain, let entryID = selectedEntryID, let entry = libraryEntry(id: entryID),
              let snapshot = transcript else { return }
        relabelRunID &+= 1
        let runID = relabelRunID
        relabelState = .running
        let meLabel = meetingMeLabel
        let source = entry.manifest.source
        let relabeler: SpeakerRelabeler = speakerRelabelerOverride ?? { [session] transcript, audio, count in
            let meeting = source == .systemAudio ? await Self.isStereoFile(audio) : false
            return try await session.relabelSpeakers(
                transcript: transcript, audioURL: audio, numberOfSpeakers: count,
                speakerSides: meeting ? SpeakerSides(stereo: audio, meLabel: meLabel) : nil
            )
        }
        relabelTask = Task { [weak self] in
            do {
                let audio = try Self.storedAudioURL(of: entry)
                let labelled = try await relabeler(snapshot, audio, count)
                try Task.checkCancellation()
                self?.finishDetectingSpeakers(runID: runID, entryID: entryID, labelled: labelled)
            } catch {
                self?.failDetectingSpeakers(runID: runID, error: error)
            }
        }
    }

    func cancelDetectingSpeakers() {
        relabelRunID &+= 1
        relabelTask?.cancel()
        relabelTask = nil
        relabelState = .idle
    }

    private func finishDetectingSpeakers(runID: Int, entryID: LibraryEntry.ID, labelled: Transcript) {
        guard relabelRunID == runID else { return }
        relabelTask = nil
        relabelState = .idle
        showingRelabelSheet = false
        guard selectedEntryID == entryID, let current = transcript else { return }
        let relabelled = current.takingSpeakers(from: labelled)
        var clearing = SpeakerAssignmentEdit(clear: Array(peopleController.speakerAssignments.keys))
        if let me = peopleController.meAssignment(in: relabelled) { clearing.assign = me.assign }
        applyTranscriptEdit(
            relabelled,
            actionName: hasDetectedSpeakers ? String(localized: "Detect Speakers Again") : String(localized: "Detect Speakers"),
            assignments: clearing.isEmpty ? nil : clearing
        )
        peopleController.nameSuggester.labelsGivenAnew(in: entryID)
        nameSpeakersByVoice(afterDetectingIn: entryID)
    }

    private func failDetectingSpeakers(runID: Int, error: Error) {
        guard relabelRunID == runID else { return }
        relabelTask = nil
        guard !(error is CancellationError) else {
            relabelState = .idle
            return
        }
        ParolaLog.error(.models, "detect speakers again failed", [.error: .error(error)])
        relabelState = .failed(FailureText.message(for: error))
    }
}
