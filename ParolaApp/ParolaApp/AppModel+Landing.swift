import Foundation
import os
import ParolaCore

/// A full pass found the entry changed since its live landing and left it alone.
struct LivePassEditedEntry: Error {}

/// A finished run on its way into the library. Every run lands through `AppModel.land(_:)`.
struct RunLanding {
    enum Kind: CaseIterable, Sendable {
        case file
        case link
        case recording
        /// A take that failed or was cut short: saved so it survives, and nothing more.
        case salvagedTake
        /// A take saved without words on purpose, watched on its Stage: it opens on its page, and nothing runs on a transcript it doesn't have.
        case audioOnlyTake
        case subtitles
        case captions
        case batchJob
        /// A link that ran in the Queue: it lands as a link does, without taking the screen.
        case queuedLink
        /// An entry's own audio run again: the result replaces what the entry held.
        case rerun
        /// A take's Retry after its transcription failed: it replaces the entry its failure saved, and is delivered as the take would have been.
        case retriedTake
        /// A watched-folder file that arrived while Parola was idle, run where the user can see it.
        case arrival
        /// A watched-folder file run out of sight while the user works on something else.
        case backgroundArrival
        /// A take that finished while another page showed: delivered as a take is, with a toast instead of the screen.
        case backgroundTake
        /// A file or link run that finished after the user opened something else or went to another page: a toast instead of the screen.
        case backgroundRun
        /// A take's live transcript, watched on its Stage: it opens in place, and the steps wait for the full pass.
        case liveTake
        /// A take's live transcript landing while another page showed.
        case backgroundLiveTake
        /// A take's full pass replacing its live transcript, then the steps the take owes.
        case livePass
    }

    let kind: Kind
    var transcript: Transcript
    var audioSource: URL?
    var source: EntrySource = .file
    var category: EntryCategory = .transcription
    var title: String?
    var titleSource: TitleSource?
    /// A take's markers, kept in its entry so every transcript it gets makes their sentences favorites.
    var takeMarkers: [TimeInterval] = []
    /// The names those markers' flags take, one per marker.
    var takeMarkerLabels: [String?] = []
    var takeNotes: [TakeNote] = []
    var startedAt: Date?
    var sourceAppBundleID: String?
    var sourceDigest: String?
    /// The library folder the entry is filed in, captured when the item was taken in; one that is gone by landing files nowhere.
    var folderID: UUID?
    var consumesAudio = false
    /// The job a `.batchJob` landing finishes.
    var batchJobID: BatchJob.ID?
    /// The entry a `.rerun` replaces.
    var rerunEntryID: LibraryEntry.ID?
    /// The options of the watched folder a `.arrival` or `.backgroundArrival` file came from.
    var watchedOptions: WatchedFolderOptions?
    /// What a `.livePass` replaces only while the entry still holds it.
    var expecting: EntryEdits?
    /// The people a replaced transcript's speakers stand for, beside your own side.
    var assigning: SpeakerAssignmentEdit?
    /// The file the batch's sidecars are named and placed after, when that isn't the audio itself.
    var sidecarsBeside: URL?
    /// A conversation's speakers, kept in the entry's manifest.
    var conversationSpeakers: [String]?
    var speakerCandidates: [SpeakerCandidate] = []
    /// Set only where a run's whole transcript of its own audio lands: the one landing Keep only the transcript may take the audio of.
    var mayRemoveAudio = false
    /// A run again of an entry's audio that wrote down all of it in the language spoken. Keep only the transcript leaves such an entry its audio;
    /// Delete audio after counts it as fully transcribed.
    var transcribedAgainInFull = false

    /// What marks the entry as a full transcription: a whole run that lost none of the audio, and that didn't take its language on trust.
    var isFullTranscription: Bool {
        (mayRemoveAudio || transcribedAgainInFull) && transcript.skippedAudio == nil && transcript.isLanguageConfirmed != false
    }

    /// For a run again: `transcribed` is false for one that translated, and one that read a track picked by hand isn't whole.
    mutating func noteTranscribedAgain(_ transcribed: Bool) {
        transcribedAgainInFull = transcribed && transcript.audioTrack == nil && !transcript.segments.isEmpty
    }

    /// The words are the take's live text, which its entry says until a full transcription replaces them.
    var isLiveText: Bool { kind == .liveTake || kind == .backgroundLiveTake }

    var policy: LandingPolicy { kind.policy }

    /// A conversation's audio is its mix, which the entry takes; its sidecars go beside its first track, under its title.
    static func batchJob(_ job: BatchJob, transcript: Transcript, title: String? = nil, transcribed: Bool = false) -> RunLanding {
        var landing = RunLanding(
            kind: .batchJob, transcript: transcript, audioSource: job.url,
            sourceDigest: job.sourceDigest, folderID: job.folderID, batchJobID: job.id, mayRemoveAudio: transcribed
        )
        if let tracks = job.tracks, let first = tracks.first {
            landing.title = title ?? job.displayName
            landing.consumesAudio = true
            landing.sidecarsBeside = first.url.deletingLastPathComponent().appendingPathComponent(job.url.lastPathComponent)
            landing.conversationSpeakers = tracks.map(\.speaker)
        }
        return landing
    }

    static func rerun(of entryID: LibraryEntry.ID, transcript: Transcript) -> RunLanding {
        RunLanding(kind: .rerun, transcript: transcript, rerunEntryID: entryID)
    }

    /// A re-run's exports go where the entry's first run put them: beside the file it came from while that is still there, else by the entry's own audio, which the rules send to the Auto-Export folder.
    /// The new transcript keeps naming that file, so the next run finds it too.
    static func rerun(of loaded: LoadedEntry, transcript: Transcript, library: URL) -> RunLanding {
        var transcript = transcript
        let imported = importedFile(of: loaded, library: library)
        if let imported { transcript.sourceURL = imported }
        var landing = rerun(of: loaded.entry.id, transcript: transcript)
        landing.source = loaded.entry.manifest.source
        landing.category = loaded.entry.category
        landing.title = loaded.entry.title
        let stillThere = imported.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        landing.audioSource = stillThere ?? loaded.document.audioURL
        return landing
    }

    /// The file an imported entry was transcribed from, as its stored transcript names it; never one inside the library.
    static func importedFile(of loaded: LoadedEntry, library: URL) -> URL? {
        guard loaded.entry.manifest.source == .file, let url = loaded.document.transcript.sourceURL, url.isFileURL,
              !AppModel.isInside(url, anyOf: [library]) else { return nil }
        return url
    }

    static func livePass(of entryID: LibraryEntry.ID, transcript: Transcript, expecting: EntryEdits) -> RunLanding {
        RunLanding(kind: .livePass, transcript: transcript, rerunEntryID: entryID, expecting: expecting)
    }
}

/// What a landing does once the run is saved. One row per kind of run, and nothing else decides.
struct LandingPolicy: Equatable, Sendable {
    enum Selection: Equatable, Sendable {
        case none
        /// The saved entry takes the selection, unless the user opened something else while it saved.
        case unlessNavigated
        /// The batch job's copy, if it is still on screen, becomes the entry; the list waits for the batch's last add.
        case batchCopy
        /// The entry keeps the selection it had, and shows the new transcript if it is open.
        case keep
    }

    enum Summary: Equatable, Sendable {
        case never
        /// The autostart rule, for an entry that took the selection.
        case whenSelected
        /// The autostart rule, whatever is on screen.
        case always
    }

    enum Export: Equatable, Sendable {
        case none
        /// The auto-export rules: beside a file, or in the chosen folder for takes and links.
        case rules
        /// The rules for the transcript alone, over the files the entry's first run wrote; its recording went out then.
        case transcriptRules
        /// The batch's presets beside the file, planned together with the rules.
        case batchPresets
    }

    var selection: Selection
    var sound: Bool
    var card: Bool
    var summary: Summary
    var export: Export
    var autoSend: Bool
    /// The file goes into Open Recent when its run starts.
    var recents: Bool
    /// A toast says the entry landed, and opens it.
    var announces = false
}

extension RunLanding.Kind {
    var policy: LandingPolicy {
        switch self {
        case .file:
            LandingPolicy(
                selection: .unlessNavigated, sound: true, card: true, summary: .whenSelected,
                export: .rules, autoSend: true, recents: true
            )
        case .link, .recording:
            LandingPolicy(
                selection: .unlessNavigated, sound: true, card: true, summary: .whenSelected,
                export: .rules, autoSend: true, recents: false
            )
        case .subtitles:
            LandingPolicy(
                selection: .unlessNavigated, sound: false, card: true, summary: .whenSelected,
                export: .rules, autoSend: true, recents: true
            )
        case .captions:
            LandingPolicy(
                selection: .unlessNavigated, sound: true, card: true, summary: .whenSelected,
                export: .rules, autoSend: true, recents: false
            )
        case .salvagedTake:
            LandingPolicy(
                selection: .none, sound: false, card: false, summary: .never,
                export: .none, autoSend: false, recents: false
            )
        case .audioOnlyTake:
            LandingPolicy(
                selection: .unlessNavigated, sound: false, card: false, summary: .never,
                export: .none, autoSend: false, recents: false
            )
        case .batchJob:
            // The run rings once when it ends, not once per file.
            LandingPolicy(
                selection: .batchCopy, sound: false, card: true, summary: .always,
                export: .batchPresets, autoSend: true, recents: false
            )
        case .queuedLink:
            LandingPolicy(
                selection: .batchCopy, sound: false, card: true, summary: .always,
                export: .rules, autoSend: true, recents: false
            )
        case .rerun:
            LandingPolicy(
                selection: .keep, sound: true, card: true, summary: .never,
                export: .transcriptRules, autoSend: false, recents: false
            )
        case .retriedTake:
            LandingPolicy(
                selection: .keep, sound: true, card: true, summary: .whenSelected,
                export: .rules, autoSend: true, recents: false
            )
        case .arrival:
            LandingPolicy(
                selection: .unlessNavigated, sound: true, card: true, summary: .whenSelected,
                export: .rules, autoSend: true, recents: false
            )
        case .backgroundArrival:
            // The lane rings once when it runs dry, not once per file.
            LandingPolicy(
                selection: .none, sound: false, card: true, summary: .always,
                export: .rules, autoSend: true, recents: false, announces: true
            )
        case .liveTake:
            LandingPolicy(
                selection: .unlessNavigated, sound: false, card: false, summary: .never,
                export: .none, autoSend: false, recents: false
            )
        case .backgroundLiveTake:
            LandingPolicy(
                selection: .none, sound: false, card: false, summary: .never,
                export: .none, autoSend: false, recents: false
            )
        case .livePass:
            LandingPolicy(
                selection: .keep, sound: true, card: true, summary: .whenSelected,
                export: .rules, autoSend: true, recents: false
            )
        case .backgroundTake, .backgroundRun:
            LandingPolicy(
                selection: .none, sound: true, card: true, summary: .always,
                export: .rules, autoSend: true, recents: false, announces: true
            )
        }
    }
}

extension AppModel {

    /// Each main-actor turn a finished run lands in: the install, the saved entry, the AI card.
    static let landingSignposter = OSSignposter(subsystem: "app.parola.app", category: "landing")

    /// The one way a finished run reaches the library: the save, which a quit waits for, then the steps its kind's policy names.
    @discardableResult
    func land(_ landing: RunLanding) -> Task<LibraryEntry, any Error> {
        let policy = landing.policy
        let navigation = loadEntryGeneration
        let namesFirst = voiceNamingMayRun(on: landing)
        let sidecars = policy.export == .batchPresets && !namesFirst ? writeBatchSidecars(landing) : nil
        let saving = saveLanding(landing, navigation: navigation)
        trackTakeWork { _ = await saving.result }
        startLandingSteps(
            after: saving, landing, navigation: navigation, sidecars: sidecars, namesByVoice: true,
            sidecarsAfterNames: policy.export == .batchPresets && namesFirst
        )
        return saving
    }

    /// The steps of a landing for an entry that is already saved: a take whose full pass failed, was dropped or never ran.
    func runLandingSteps(for entry: LibraryEntry, landing: RunLanding) {
        startLandingSteps(
            after: Task { entry }, landing, navigation: loadEntryGeneration, sidecars: nil, namesByVoice: false,
            sidecarsAfterNames: false
        )
    }

    private func startLandingSteps(
        after saving: Task<LibraryEntry, any Error>, _ saved: RunLanding, navigation: Int,
        sidecars eager: Task<[ExportJobResult], Never>?, namesByVoice: Bool, sidecarsAfterNames: Bool
    ) {
        let policy = saved.policy
        landingSteps = Task { [weak self] in
            let entry = try? await saving.value
            guard let self else { return }
            if let entry { beginLandingSteps(of: entry.id) }
            if let entry { announceLanding(entry, saved) }
            let landing = namesByVoice ? await self.namesByVoice(saved, entry: entry) : saved
            let sidecars = sidecarsAfterNames ? writeBatchSidecars(landing) : eager
            // Exports read nothing the AI writes, so they don't wait for the card.
            var exports: Task<ExportBatch, Never>?
            var originals = sidecars
            var skippedForNoFolder = false
            if policy.export == .rules || policy.export == .transcriptRules {
                exports = exportTranscript(
                    landing.transcript, audioSource: landing.audioSource, source: landing.source, entry: entry,
                    title: landing.title, folderOptions: landing.watchedOptions
                )
                originals = exports.map { batch in Task { await batch.value.results } }
                skippedForNoFolder = exports == nil && autoExportRulesNeedMissingFolder(landing)
            }
            var recording: Task<Bool, Never>?
            if policy.export == .rules, let entry {
                recording = exportRecording(of: entry, source: landing.source, folderOptions: landing.watchedOptions)
            }
            var document: Task<Bool, Never>?
            if policy.export == .rules || policy.export == .transcriptRules, let entry { document = exportDocument(of: entry) }
            if let entry, queueAutoTranslation(for: entry, landing: landing) != nil, policy.export != .none {
                exportTranslatedSubtitles(of: entry, landing: landing, originals: originals)
            }
            if let entry { await finishLanding(entry, landing, navigation: navigation) }
            let exported = await exports?.value
            let recorded = await recording?.value ?? true
            let documented = await document?.value ?? true
            let besideFile = await sidecars?.value ?? []
            guard let entry else { return }
            endLandingSteps(of: entry.id)
            let exportsWrote = !skippedForNoFolder && recorded && documented
                && (exported.map(Self.wroteEverything) ?? true) && besideFile.allSatisfy { $0.error == nil }
            await audioRemoval.settleAudio(of: entry, after: landing, exportsWrote: exportsWrote)
        }
    }

    /// Waits for every step of the last landing, exports and delivery included.
    func awaitLandingSteps() async {
        await landingSteps?.value
    }

    nonisolated static func wroteEverything(_ batch: ExportBatch) -> Bool {
        batch.problem == nil && batch.results.allSatisfy { $0.error == nil }
    }

    /// Rules that would write a landing's transcript into an Auto-Export folder that isn't chosen: `exportTranscript` skips them and returns nothing.
    func autoExportRulesNeedMissingFolder(_ landing: RunLanding) -> Bool {
        guard settings.autoExportFolder == nil, sidecarRoute(audioSource: landing.audioSource, source: landing.source) == .autoExportFolder else {
            return false
        }
        let planned = AutoExportEngine.plannedPresets(
            rules: autoExportRules, sourceExtension: landing.audioSource?.pathExtension ?? "vtt", presets: exportPresets
        )
        return !planned.isEmpty
    }

    /// Completion paths await this so a long regex pass can't hitch the UI as results land. Captions and subtitles fetched from a link say no to hesitations; every other path takes the Transcription Defaults switch.
    func postProcessDetached(_ transcript: Transcript, removingHesitations: Bool = true) async -> Transcript {
        if let postProcessOperation { return await postProcessOperation(transcript) }
        var processor = ruleLists.transcriptPostProcessor
        processor.removesHesitations = removingHesitations && settings.removeHesitations
        return await processor.applyOffActor(transcript)
    }

    private func saveLanding(_ landing: RunLanding, navigation: Int) -> Task<LibraryEntry, any Error> {
        if let entryID = landing.rerunEntryID {
            if !landing.mayRemoveAudio { audioRemoval.keepAudio(of: entryID) }
            voiceTranscriptReplacing(entryID)
            return replaceEntry(entryID, with: landing)
        }
        let beforeSave = beforeLandingSave
        let folderID = libraryFolders.resolved(landing.folderID ?? landing.watchedOptions?.libraryFolderID)
        let saving = Task { [weak self, library] in
            func add(audio: URL?, title: String?) async throws -> LibraryEntry {
                try await library.add(
                    transcript: landing.transcript,
                    audioSource: audio,
                    category: landing.category,
                    title: title,
                    titleSource: landing.titleSource,
                    sourceDigest: landing.sourceDigest,
                    source: landing.source,
                    consumesAudio: landing.consumesAudio,
                    takeMarkers: landing.takeMarkers,
                    takeMarkerLabels: landing.takeMarkerLabels,
                    takeNotes: landing.takeNotes,
                    sourceAppBundleID: landing.sourceAppBundleID,
                    folderID: folderID,
                    conversationSpeakers: landing.conversationSpeakers,
                    speakerCandidates: landing.speakerCandidates,
                    startedAt: landing.startedAt,
                    isFullTranscription: landing.isFullTranscription,
                    isLiveText: landing.isLiveText
                )
            }
            do {
                try await beforeSave?()
                let entry: LibraryEntry
                do {
                    entry = try await add(audio: landing.audioSource, title: landing.title)
                } catch {
                    // A disk pulled out or a file deleted while it ran takes the sound with it, not the words.
                    guard let audio = landing.audioSource, !landing.consumesAudio, !landing.transcript.segments.isEmpty,
                          (try? await OffMain.io { FileManager.default.fileExists(atPath: audio.path) }) == false else { throw error }
                    entry = try await add(audio: nil, title: landing.title ?? audio.deletingPathExtension().lastPathComponent)
                    ParolaLog.notice(.library, "a transcript was saved without its audio: the file was gone", [.error: .error(error)])
                    self?.warn(Self.savedWithoutAudioMessage(audio.lastPathComponent), title: .savedWithoutAudio)
                }
                self?.audioRemoval.entryLanded(entry.id)
                self?.place(entry, landing, navigation: navigation)
                return entry
            } catch {
                self?.reportLandingFailure(landing, error)
                throw error
            }
        }
        if landing.policy.selection == .batchCopy { batchLibraryAdds.append(saving) }
        return saving
    }

    /// Favorites, notes, the speaker map, the names turned down and the card metadata all name segments and labels the re-run replaced; a take's markers pick favorites anew.
    /// A full pass keeps no earlier transcript to go back to, so what was asked of the live one goes over to it, and a run still writing lands on it.
    private func replaceEntry(_ entryID: LibraryEntry.ID, with landing: RunLanding) -> Task<LibraryEntry, any Error> {
        if landing.expecting == nil { aiJobs.cancelAll(for: entryID) }
        let transcript = landing.transcript
        return Task { [weak self, library] in
            do {
                if let expected = landing.expecting {
                    guard try await library.replaceTranscript(of: entryID, with: transcript, ifStill: expected, carryingWork: true) else {
                        throw LivePassEditedEntry()
                    }
                } else if landing.kind == .rerun {
                    try await library.replaceTranscriptKeepingPrevious(transcript, for: entryID)
                } else {
                    try await library.updateTranscript(transcript, for: entryID)
                }
                try await library.setTranscriptionDetails(
                    modelName: transcript.modelName, language: transcript.language, isFullTranscription: landing.isFullTranscription, for: entryID
                )
                if landing.expecting == nil {
                    let stored = try await library.replaceFavoritesWithTakeMarkers(in: transcript.segments, for: entryID)
                    for segmentID in stored.segmentNotes.keys.compactMap(Int.init) {
                        try await library.setSegmentNote(nil, segmentID: segmentID, for: entryID)
                    }
                }
                let me = self?.peopleController.meAssignment(in: transcript)
                let assigning = landing.assigning
                try await library.mutateSpeakerAssignments(for: entryID) { map in
                    map = [:]
                    me?.apply(to: &map)
                    assigning?.apply(to: &map)
                }
                try await library.mutateSpeakerNameSuggestions(for: entryID) { $0.dismissed = [] }
                var entry = try await library.setCardMetadata(aiTitle: nil, shortSummary: nil, for: entryID)
                // A take saved untranscribed loses its note now that it has words; a title the user typed is theirs.
                if entry.manifest.titleSource == nil, let stored = entry.manifest.title,
                   let transcribed = Self.transcribedTitle(from: stored) {
                    entry = try await library.replaceStoredTitle(transcribed, for: entryID)
                }
                var placed = landing
                if landing.expecting != nil, let stored = try? await library.load(entryID) { placed.transcript = stored.document.transcript }
                self?.place(entry, placed, navigation: 0)
                return entry
            } catch is LivePassEditedEntry {
                throw LivePassEditedEntry()
            } catch {
                self?.reportLandingFailure(landing, error)
                throw error
            }
        }
    }

    /// Where each file's sidecars landed, which is not always `<stem>.<ext>`.
    private func writeBatchSidecars(_ landing: RunLanding) -> Task<[ExportJobResult], Never>? {
        guard let jobID = landing.batchJobID, let source = landing.sidecarsBeside ?? landing.audioSource else { return nil }
        let choices = batchJobChoices[jobID]
        var sidecarSource = SidecarSource(besideFile: source)
        if let folder = choices?.exportFolder {
            sidecarSource.directory = folder
            sidecarSource.createsDirectory = true
            sidecarSource.owner = SidecarSource.sharedFolderOwner(of: source)
        }
        let presets = choices?.exportFormats.map { $0.map(formatPreset(for:)) } ?? batchExportPresets
        guard let sidecars = writeSidecars(landing.transcript, presets: presets, source: sidecarSource) else { return nil }
        return Task { [weak self] in
            let results = await sidecars.value
            self?.batchExports[jobID] = BatchJobExports(results)
            self?.noteSidecarFailures(results, beside: source)
            return results
        }
    }

    private func place(_ entry: LibraryEntry, _ landing: RunLanding, navigation: Int) {
        if landing.policy.selection == .keep {
            let interval = Self.landingSignposter.beginInterval("install")
            refreshLibrary()
            if selectedEntryID == entry.id {
                installStoredTranscript(landing.transcript)
                adoptLoadedMediaDuration()
            }
            Self.landingSignposter.endInterval("install", interval)
            if let jobID = landing.batchJobID { landBatchJobEntry(entry.id, jobID: jobID) }
            return
        }
        let interval = Self.landingSignposter.beginInterval("entry")
        defer { Self.landingSignposter.endInterval("entry", interval) }
        switch landing.policy.selection {
        case .none:
            landLibraryEntry(entry)
        case .unlessNavigated:
            landLibraryEntry(entry)
            // library.add copies media for seconds; a user who navigated meanwhile keeps their selection.
            if loadEntryGeneration == navigation, selectedEntryID == nil { selectLanded(entry.id) }
        case .batchCopy:
            if let jobID = landing.batchJobID { landBatchJobEntry(entry.id, jobID: jobID) }
        case .keep:
            break
        }
    }

    private func reportLandingFailure(_ landing: RunLanding, _ error: any Error) {
        let message: LogMessage = landing.rerunEntryID != nil
            ? "re-transcription could not be saved" : "transcript could not be saved to the library"
        ParolaLog.error(.library, message, [.error: .error(error)])
        warn(Self.landingFailureMessage(landing, reason: FailureText.message(for: error)), title: .libraryNotSaved)
    }

    nonisolated static func savedWithoutAudioMessage(_ name: String, bundle: Bundle = .main) -> String {
        String(localized: "\(name) isn't there anymore, so its transcript is in your library without the audio.", bundle: bundle)
    }

    nonisolated static func landingFailureMessage(
        _ landing: RunLanding, reason: String, bundle: Bundle = .main
    ) -> String {
        switch landing.kind {
        case .rerun, .retriedTake, .livePass:
            return String(localized: "The transcript ran again, but Parola couldn't save the result. \(reason)", bundle: bundle)
        case .audioOnlyTake:
            return String(
                localized: "The recording is still open, but Parola couldn't save it to your library. \(reason)", bundle: bundle
            )
        case .batchJob, .queuedLink, .backgroundArrival, .backgroundTake, .backgroundRun:
            // A take goes by its title, its file being a working copy with a made-up name; a link goes by its video's.
            let name = (landing.kind == .backgroundTake ? landing.title : landing.title ?? landing.audioSource?.lastPathComponent) ?? ""
            return String(
                localized: "\(name) was transcribed, but Parola couldn't save it to your library. \(reason)", bundle: bundle
            )
        default:
            return String(
                localized: "The transcript is still open, but Parola couldn't save it to your library. \(reason)",
                bundle: bundle
            )
        }
    }

    /// The sound and the toast need no speaker names, so they don't wait for a voice pass.
    private func announceLanding(_ entry: LibraryEntry, _ landing: RunLanding) {
        let policy = landing.policy
        if policy.sound, landing.batchJobID == nil {
            let isTake = [.recording, .liveTake, .backgroundLiveTake].contains(landing.kind)
            runFinished(finishedEntryRun(entry, transcript: landing.transcript), hasNotice: policy.announces || isTake)
        }
        if policy.announces {
            arrivalNotice = ArrivalNotice(landed: entry, origin: ArrivalNotice.Origin(landing.kind))
        }
    }

    private func finishLanding(_ entry: LibraryEntry, _ landing: RunLanding, navigation: Int) async {
        let policy = landing.policy
        let card = policy.card ? enqueueCardMetadata(for: entry.id, transcript: landing.transcript) : nil
        switch policy.summary {
        case .never:
            break
        case .whenSelected:
            if loadEntryGeneration == navigation, selectedEntryID == entry.id, self.transcript?.summary == nil {
                applyAutostartSummary(to: entry.id, transcript: landing.transcript)
            }
        case .always:
            applyAutostartSummary(to: entry.id, transcript: landing.transcript)
        }
        if policy.card { peopleController.nameSuggester.transcriptLanded(in: entry.id, transcript: landing.transcript) }
        // Delivery sends the AI title, so only a send waits for the card.
        let targets = landing.watchedOptions?.sendTargets
        guard policy.autoSend, delivery.canAutoSend(to: targets) else { return }
        await card?.value
        await delivery.autoSendEntry(entry.id, to: targets)
    }
}
