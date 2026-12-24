import AppKit
import Synchronization
import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// A live session the test drives: lines go in by `push`, and Stop either ends the stream or parks for good.
private actor ScriptedLiveSession: StreamingTranscriber {
    private let stream: AsyncStream<StreamingEvent>
    private let events: AsyncStream<StreamingEvent>.Continuation
    private let parksOnStop: Bool
    private let holdsStart: Bool
    private let loaded: AsyncStream<Void>
    private let loader: AsyncStream<Void>.Continuation

    init(parksOnStop: Bool = false, holdsStart: Bool = false) {
        (stream, events) = AsyncStream.makeStream()
        (loaded, loader) = AsyncStream.makeStream()
        self.parksOnStop = parksOnStop
        self.holdsStart = holdsStart
    }

    nonisolated func push(_ event: StreamingEvent) { events.yield(event) }

    nonisolated func finishLoading() { loader.finish() }

    func start(
        options: TranscriptionOptions, speakerLabeler: (any StreamingSpeakerLabeler)?, downloadProgress: (@Sendable (Double) -> Void)?
    ) async throws -> AsyncStream<StreamingEvent> {
        if holdsStart { for await _ in loaded {} }
        return stream
    }

    func stop() async {
        if parksOnStop { try? await Task.sleep(for: .seconds(3600)) }
        events.finish()
    }

    func cancel() async { events.finish() }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Live meeting landing", .serialized)
    struct LiveMeetingLandingTests {
        private func makeModel(clock: any Clock<Duration> = ContinuousClock(), library: URL? = nil, comingDown: [String] = []) -> AppModel {
            let defaults = temporaryDefaults()
            defaults.set(comingDown, forKey: "downloadsUnderWay")
            let model = AppModel(bootstrap: AppBootstrap(
                mode: .test,
                library: library ?? makeTempLibraryURL("live-meeting"),
                defaultsOverride: defaults,
                sideEffects: [],
                filePicker: TestFilePicker(),
                clock: clock
            ))
            model.settings.recordingCountInSeconds = 0
            model.freeDiskSpaceProvider = { 50_000_000_000 }
            model.cardMetadataOperation = { _ in nil }
            return model
        }

        private func line(_ id: Int, _ text: String, speaker: String? = nil) -> StreamingEvent {
            .confirmed(TranscriptSegment(id: id, start: Double(id), end: Double(id) + 0.9, text: " " + text, speaker: speaker))
        }

        private func startLiveTake(_ model: AppModel, session: ScriptedLiveSession) async throws {
            await model.awaitModelListRefresh()
            model.settings.selectedModel = "openai_whisper-tiny"
            model.liveTranscriberOverride = { _ in session }
            try await startMeteredTake(model, source: .systemAudio, seconds: 2)
            await waitUntil { model.liveMeeting?.session != nil && model.recording?.hasLiveText == true }
        }

        /// A take whose second speaker was named Anna during the meeting: lines 0 and 1 are hers, line 2 is Speaker 3's.
        private func stopNamedTake(_ model: AppModel) async throws {
            let session = ScriptedLiveSession()
            try await startLiveTake(model, session: session)
            session.push(line(0, "first from anna", speaker: "Speaker 2"))
            session.push(line(1, "second from anna", speaker: "Speaker 2"))
            session.push(line(2, "from someone else", speaker: "Speaker 3"))
            await waitUntil { model.liveSegments.count == 3 }
            model.nameLiveSpeaker("Speaker 2", to: "Anna")
            model.stopRecordingAndTranscribe()
        }

        private func installFullPass(_ turns: [(start: Double, end: Double, text: String, speaker: String)], gate: MockTranscriberGate? = nil) async {
            await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(
                segments: turns.map { TranscriptSegmentSeed(start: $0.start, end: $0.end, text: $0.text, speaker: $0.speaker) },
                gate: gate
            ))
        }

        private func storedSpeakers(_ model: AppModel, _ id: LibraryEntry.ID) async throws -> [String?] {
            try await model.library.load(id).document.transcript.segments.map(\.speaker)
        }

        /// A Mac take with a scripted live session and two lines in, stopped; the model stays on its Stage.
        private func stopLiveTake(_ model: AppModel, session: ScriptedLiveSession, lines: [String]) async throws {
            await model.awaitModelListRefresh()
            model.settings.selectedModel = "openai_whisper-tiny"
            model.liveTranscriberOverride = { _ in session }
            try await startMeteredTake(model, source: .systemAudio, seconds: 2)
            await waitUntil { model.liveMeeting?.session != nil && model.recording?.hasLiveText == true }
            for (index, text) in lines.enumerated() { session.push(line(index, text)) }
            await waitUntil { model.liveSegments.count == lines.count }
            model.stopRecordingAndTranscribe()
        }

        private func storedTexts(_ model: AppModel, _ id: LibraryEntry.ID) async throws -> [String] {
            try await model.library.load(id).document.transcript.segments.map { $0.text.trimmingCharacters(in: .whitespaces) }
        }

        @Test("the live transcript lands at once, then the full pass replaces it on the take's own audio")
        func passReplacesTheLiveTranscript() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installMockTranscriber(segments: [(0, 1, "full pass words")], gate: gate)
                let model = makeModel()
                try await stopLiveTake(model, session: ScriptedLiveSession(), lines: ["live words one", "live words two"])

                let entry = try #require(await landedEntry(model))
                let live = try await storedTexts(model, entry.id).joined(separator: " ").lowercased()
                #expect(live.contains("live words one") && live.contains("live words two"))
                let running = await waitUntil { model.livePassStates[entry.id] != nil }
                #expect(running)
                await gate.open()

                let replaced = await waitUntil { (try? await storedTexts(model, entry.id)) == ["full pass words"] }
                #expect(replaced)
                let stored = try await model.library.load(entry.id)
                #expect(stored.document.transcript.modelName == "mock")
                #expect(stored.document.audioURL != nil)
                let cleared = await waitUntil { model.livePassStates[entry.id] == nil && model.recoveryCheckpointFiles.isEmpty }
                #expect(cleared)
                #expect(try await model.library.load(entry.id).entry.holdsLiveText == false)
            }
        }

        /// A take with a named speaker whose full pass a quit cuts off; nothing of that run of Parola holds its checkpoint any more.
        private func quitDuringThePass(
            gate: MockTranscriberGate, setUp: (AppModel) -> Void = { _ in }
        ) async throws -> (library: URL, entry: LibraryEntry.ID) {
            let model = makeModel()
            model.settings.selectedLanguage = "en"
            setUp(model)
            try await stopNamedTake(model)
            let entry = try #require(await landedEntry(model))
            let running = await waitUntil { model.runningLivePass?.entryID == entry.id }
            #expect(running)
            await waitUntil { !model.hasPendingTakeWork }
            await model.pendingRecoveryWrite?.value
            #expect(try checkpoints(in: model.library.libraryURL).map(\.launches) == [1], "a crash from here on would count")
            model.quitPending = true
            await model.flushForQuit(flushDiagnostics: nil)

            var options = try #require(try checkpoints(in: model.library.libraryURL).first?.options)
            options.model = Self.goneModel
            let gone = try JSONEncoder().encode(options)
            try rewriteCheckpoints(in: model.library.libraryURL) { checkpoint in
                #expect(checkpoint.kind == .livePass)
                #expect(checkpoint.launches == 0, "a quit doesn't")
                checkpoint.runOptions = gone
                checkpoint.owner = nil
            }
            return (model.library.libraryURL, entry.id)
        }

        private func checkpointFiles(in library: URL) throws -> [URL] {
            try FileManager.default.contentsOfDirectory(
                at: library.appendingPathComponent("recovery", isDirectory: true), includingPropertiesForKeys: nil
            ).filter { $0.pathExtension == "json" }
        }

        private func checkpoints(in library: URL) throws -> [RecoveryCheckpoint] {
            try checkpointFiles(in: library).map { try JSONDecoder().decode(RecoveryCheckpoint.self, from: Data(contentsOf: $0)) }
        }

        private func rewriteCheckpoints(in library: URL, _ change: (inout RecoveryCheckpoint) -> Void) throws {
            let files = try checkpointFiles(in: library)
            #expect(files.count == 1)
            for file in files {
                var checkpoint = try JSONDecoder().decode(RecoveryCheckpoint.self, from: Data(contentsOf: file))
                change(&checkpoint)
                try JSONEncoder().encode(checkpoint).write(to: file)
            }
        }

        private static let installedModel = "apple-speech-analyzer"
        /// No other test can have put this one in the models folder they share.
        private static let goneModel = "a-model-this-mac-lost"

        @Test("a full pass a quit cut off is finished by the next launch as its take was set up, names included")
        func nextLaunchFinishesThePass() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                let log = MockTranscriberLog()
                await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(
                    segments: [
                        TranscriptSegmentSeed(start: 0, end: 1.9, text: "full one", speaker: "Speaker 1"),
                        TranscriptSegmentSeed(start: 2, end: 2.9, text: "full two", speaker: "Speaker 2"),
                    ], gate: gate, log: log
                ))
                let quit = try await quitDuringThePass(gate: gate) { $0.settings.expectedSpeakersRaw = 3 }
                await gate.open()

                let relaunched = makeModel(library: quit.library)
                relaunched.settings.selectedModel = Self.installedModel
                relaunched.settings.selectedLanguage = "it"

                let replaced = await waitUntil { (try? await storedTexts(relaunched, quit.entry)) == ["full one", "full two"] }
                #expect(replaced)
                #expect(try await storedSpeakers(relaunched, quit.entry) == ["Anna", "Speaker 2"])
                let options = try #require(await log.options.last)
                #expect(options.expectedSpeakers == 3)
                #expect(options.language == "en")
                let settled = await waitUntil {
                    relaunched.livePassStates[quit.entry] == nil && relaunched.recoveryCheckpointFiles.isEmpty
                }
                #expect(settled)
                #expect(relaunched.pendingRecovery == nil)
                #expect(try await relaunched.library.load(quit.entry).entry.holdsLiveText == false)
                #expect(await relaunched.library.list().count == 1)
            }
        }

        @Test("Keep only the transcript takes the audio of a take the next launch finished, unless it was kept by hand", arguments: [false, true])
        func finishedTakeMayLoseItsAudio(kept: Bool) async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installFullPass([(0, 2.9, "full pass words", "Speaker 1")], gate: gate)
                let quit = try await quitDuringThePass(gate: gate)
                await gate.open()
                if kept { try await LibraryStore(libraryURL: quit.library, extraIndexer: nil).setKeepsAudio(true, for: [quit.entry]) }

                let relaunched = makeModel(library: quit.library)
                relaunched.settings.selectedModel = Self.installedModel
                relaunched.settings.removesTranscribedAudio = true

                let settled = await waitUntil {
                    let texts = try? await storedTexts(relaunched, quit.entry)
                    return texts == ["full pass words"] && relaunched.recoveryCheckpointFiles.isEmpty
                }
                #expect(settled)
                await relaunched.awaitLandingSteps()
                #expect((relaunched.audioRemoval.pendingAudioRemovals[quit.entry] != nil) == !kept)
            }
        }

        @Test("a pass whose model was still coming down waits for it, and a launch that never started it doesn't count")
        func passWaitsForItsModel() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installFullPass([(0, 2.9, "full pass words", "Speaker 1")], gate: gate)
                let quit = try await quitDuringThePass(gate: gate)
                await gate.open()

                let relaunched = makeModel(library: quit.library, comingDown: [Self.goneModel])
                await relaunched.awaitModelListRefresh()
                await settle()
                #expect(relaunched.livePassStates[quit.entry] == nil)
                #expect(relaunched.showsLiveTextLine(for: quit.entry))
                #expect(try checkpoints(in: quit.library).map(\.launches) == [0])

                relaunched.availableModels = [ModelInfo(
                    name: Self.goneModel, label: "Back again", approximateSizeBytes: nil, isMultilingual: true, isInstalled: true
                )]
                relaunched.resumeLivePasses()

                let replaced = await waitUntil { (try? await storedTexts(relaunched, quit.entry)) == ["full pass words"] }
                #expect(replaced)
            }
        }

        enum Hindrance: CaseIterable {
            case edited, starred, translated, audioDeleted, noModelForTheLanguage, triedTooOften
        }

        @Test("the next launch leaves live text alone that somebody changed or that can't be transcribed, and it stays marked", arguments: Hindrance.allCases)
        func nextLaunchLeavesItAlone(_ hindrance: Hindrance) async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installFullPass([(0, 2.9, "full pass words", "Speaker 1")], gate: gate)
                let quit = try await quitDuringThePass(gate: gate) {
                    if hindrance == .noModelForTheLanguage { $0.settings.selectedLanguage = "la" }
                }
                await gate.open()
                let store = LibraryStore(libraryURL: quit.library, extraIndexer: nil)
                switch hindrance {
                case .edited: try await store.mutateTranscript(for: quit.entry) { $0.segments[0].text = "edited by hand" }
                case .starred: try await store.setFavoriteSegments([1], for: quit.entry)
                case .translated: try await store.mutateTranscript(for: quit.entry) { $0.translation = Self.translation }
                case .audioDeleted: try await store.deleteAudio(of: quit.entry)
                case .noModelForTheLanguage: break
                case .triedTooOften: try rewriteCheckpoints(in: quit.library) { $0.launches = AppModel.livePassLaunchLimit }
                }
                let before = try await store.load(quit.entry).document.transcript

                let relaunched = makeModel(library: quit.library)
                relaunched.settings.selectedModel = Self.installedModel

                let settled = await waitUntil { relaunched.recoveryCheckpointFiles.isEmpty }
                #expect(settled)
                await relaunched.awaitLandingSteps()
                await settle()
                #expect(relaunched.livePassStates[quit.entry] == nil)
                let kept = try await relaunched.library.load(quit.entry)
                #expect(kept.document.transcript.segments == before.segments)
                #expect(kept.document.transcript.translation == before.translation)
                #expect(kept.entry.holdsLiveText)
                #expect(relaunched.showsLiveTextLine(for: quit.entry))
                #expect(relaunched.canTranscribeLiveText(of: quit.entry) == (hindrance != .audioDeleted))
            }
        }

        private nonisolated static let translation = TranscriptTranslation(
            targetLanguage: "it", segments: [0: "parole tradotte"], createdAt: Date(timeIntervalSince1970: 1_800_000_000), provider: "test"
        )

        @Test("a translation made while the pass runs stays, with the live text it was made from", arguments: [false, true])
        func translationBeatsThePass(open: Bool) async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installMockTranscriber(segments: [(0, 1, "full pass words")], gate: gate)
                let model = makeModel()
                try await stopLiveTake(model, session: ScriptedLiveSession(), lines: ["live words"])
                let entry = try #require(await landedEntry(model))
                await waitUntil { model.runningLivePass?.entryID == entry.id }
                try await model.library.mutateTranscript(for: entry.id) { $0.translation = Self.translation }
                if open { _ = try await model.openEntry(entry.id) } else { model.goHome() }
                await gate.open()

                let settled = await waitUntil { model.livePassStates[entry.id] == nil && model.runningLivePass == nil }
                #expect(settled)
                #expect(try await storedTexts(model, entry.id) == ["live words"])
                let stored = try await model.library.load(entry.id)
                #expect(stored.document.transcript.translation == Self.translation)
                #expect(stored.entry.holdsLiveText)
            }
        }

        @Test("words still being typed when the pass comes in count as an edit, so the live text stays with them")
        func typingBeatsThePass() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installMockTranscriber(segments: [(0, 1, "full pass words")], gate: gate)
                let model = makeModel()
                try await stopLiveTake(model, session: ScriptedLiveSession(), lines: ["live words"])
                let entry = try #require(await landedEntry(model))
                await waitUntil { model.runningLivePass?.entryID == entry.id }
                _ = try await model.openEntry(entry.id)
                let segment = try #require(model.transcript?.segments.first)
                model.isEditingTranscriptText = true
                model.transcriptTextFlush = TranscriptTextFlush(owner: ObjectIdentifier(model)) {
                    _ = model.commitTranscriptText(
                        entryID: entry.id, runs: [TranscriptTextRun(segmentID: segment.id, text: "my own words", paragraph: 0, speaker: segment.speaker)],
                        layout: TranscriptParagraphBuilder.Options(showsSpeakers: false), actionName: "Typing"
                    )
                }
                await gate.open()

                let settled = await waitUntil { model.livePassStates[entry.id] == nil && model.runningLivePass == nil }
                #expect(settled)
                #expect(model.transcript?.segments.first?.text == "my own words")
                await model.flushPendingTranscriptSave()
                #expect(try await storedTexts(model, entry.id) == ["my own words"])
            }
        }

        @Test("Stop on the full pass is final: the live text stays marked and no launch goes on with it")
        func stoppedPassIsNotTakenUp() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installMockTranscriber(segments: [(0, 1, "full pass words")], gate: gate)
                let model = makeModel()
                try await stopLiveTake(model, session: ScriptedLiveSession(), lines: ["live words"])
                let entry = try #require(await landedEntry(model))
                await waitUntil { model.runningLivePass?.entryID == entry.id }

                model.dropLivePass(for: entry.id)

                #expect(model.recoveryCheckpointFiles.isEmpty)
                #expect(try await model.library.load(entry.id).entry.holdsLiveText)
                let shown = await waitUntil { model.showsLiveTextLine(for: entry.id) }
                #expect(shown)
                await gate.open()
            }
        }

        @Test("the line's button runs live text nobody touched at once, and asks before it replaces text somebody edited", arguments: [false, true])
        func lineAsksBeforeReplacingAnEdit(edited: Bool) async throws {
            let wav = try makeTakeWAV("live-text-line")
            defer { try? FileManager.default.removeItem(at: wav) }
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installMockTranscriber(segments: [(0, 1, "full pass words")], gate: gate)
                let model = makeModel()
                await model.awaitModelListRefresh()
                model.settings.selectedModel = Self.installedModel
                let live = Transcript(
                    segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "live words")], language: "en", modelName: "live"
                )
                let entry = try await model.library.add(transcript: live, audioSource: wav, category: .meeting, isLiveText: true)
                try await model.library.stampLiveText(of: entry.id, landed: model.library.edits(of: entry.id))
                if edited { try await model.library.mutateTranscript(for: entry.id) { $0.segments[0].text = "edited by hand" } }
                await model.refreshLibraryAndWait()
                _ = try await model.openEntry(entry.id)

                model.transcribeFromPassLine()

                if edited {
                    let asked = await waitUntil { model.pendingRetranscribe != nil }
                    #expect(asked)
                    #expect(model.retranscribeRequest == nil)
                    await gate.open()
                    await settle()
                    #expect(try await storedTexts(model, entry.id) == ["edited by hand"])
                } else {
                    let running = await waitUntil { model.retranscribeRequest?.entryID == entry.id }
                    #expect(running)
                    #expect(model.pendingRetranscribe == nil)
                    await gate.open()
                    let replaced = await waitUntil { (try? await storedTexts(model, entry.id)) == ["full pass words"] }
                    #expect(replaced)
                    await waitUntil { model.retranscribeRequest == nil }
                    #expect(try await model.library.load(entry.id).entry.holdsLiveText == false)
                }
            }
        }

        @Test("a meeting's full pass copies the recording to Auto-Export, and Keep only the transcript waits for that copy",
              arguments: [true, false])
        func passCopiesTheRecording(folderTakesIt: Bool) async throws {
            let exports = FileManager.default.temporaryDirectory
                .appendingPathComponent("parola-pass-copy-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
            defer {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exports.path)
                try? FileManager.default.removeItem(at: exports)
            }
            try await withMocksCleared(.transcriber) {
                await installMockTranscriber(segments: [(0, 1, "full pass words")])
                let model = makeModel()
                #expect(model.setAutoExportFolder(exports))
                model.settings.autoExportRecording = true
                model.settings.removesTranscribedAudio = true
                if !folderTakesIt { try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: exports.path) }
                try await stopLiveTake(model, session: ScriptedLiveSession(), lines: ["live words"])

                let entry = try #require(await landedEntry(model))
                let replaced = await waitUntil { (try? await storedTexts(model, entry.id)) == ["full pass words"] }
                await waitUntil { model.livePassStates[entry.id] == nil }
                await model.awaitLandingSteps()
                await waitUntil { model.entriesFinishingLanding[entry.id] == nil }
                let copies = (try? FileManager.default.contentsOfDirectory(atPath: exports.path)) ?? []
                let stored = try await model.library.load(entry.id)

                #expect(replaced)
                #expect(stored.document.audioURL != nil)
                if folderTakesIt {
                    #expect(copies.count == 1, "the recording's copy")
                    #expect(model.audioRemoval.pendingAudioRemovals[entry.id] != nil)
                } else {
                    #expect(copies.isEmpty)
                    #expect(model.audioRemoval.pendingAudioRemovals[entry.id] == nil)
                    #expect(model.nonFatalWarning == AudioRemovalController.audioKeptForExportsNote(title: LibraryEntryDisplay.title(for: stored.entry)))
                }
            }
        }

        @Test("naming a live speaker renames the lines already shown and the next one that arrives")
        func namingRenamesPastAndComingLines() async throws {
            try await withMocksCleared(.transcriber) {
                let model = makeModel()
                let session = ScriptedLiveSession()
                try await startLiveTake(model, session: session)
                session.push(line(0, "hello there", speaker: "Speaker 2"))
                session.push(line(1, "hi back", speaker: "Speaker 3"))
                await waitUntil { model.liveSegments.count == 2 }

                model.nameLiveSpeaker("Speaker 2", to: "Anna")
                #expect(model.liveSegments.map(\.speaker) == ["Anna", "Speaker 3"])

                session.push(line(2, "and me again", speaker: "Speaker 2"))
                let shown = await waitUntil { model.liveSegments.count == 3 }
                #expect(shown)
                #expect(model.liveSegments.map(\.speaker) == ["Anna", "Speaker 3", "Anna"])
                #expect(model.liveTranscriptPlainText().hasPrefix("Anna: hello there"))
                model.cancelLiveMeeting(includingStopping: true)
            }
        }

        @Test("a name given during the take lands in the entry, linked to a new person")
        func landingWritesTheNameAndPerson() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installMockTranscriber(segments: [(0, 3, "full pass words")], gate: gate)
                let model = makeModel()
                try await stopNamedTake(model)

                let entry = try #require(await landedEntry(model))
                let speakers = try await storedSpeakers(model, entry.id)
                #expect(Set(speakers) == ["Anna", "Speaker 3"])
                let named = model.peopleController.people.first { $0.name == "Anna" }
                let anna = try #require(named)
                let linked = await waitUntil { (try? await model.library.load(entry.id).entry.speakerAssignments) == ["Anna": anna.id] }
                #expect(linked)
                await gate.open()
                let ended = await waitUntil { model.livePassStates[entry.id] == nil && model.runningLivePass == nil }
                #expect(ended, "the full pass ends before its mock transcriber goes")
            }
        }

        @Test("the full pass takes the live name onto the speaker who spoke at the same times, and still replaces the text")
        func fullPassCarriesTheName() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installFullPass([(0, 1.9, "full one", "Speaker 1"), (2, 2.9, "full two", "Speaker 2")], gate: gate)
                let model = makeModel()
                try await stopNamedTake(model)

                let entry = try #require(await landedEntry(model))
                let running = await waitUntil { model.livePassStates[entry.id] != nil }
                #expect(running)
                await gate.open()

                let replaced = await waitUntil { (try? await storedTexts(model, entry.id)) == ["full one", "full two"] }
                #expect(replaced)
                #expect(try await storedSpeakers(model, entry.id) == ["Anna", "Speaker 2"])
                let named = model.peopleController.people.first { $0.name == "Anna" }
                let anna = try #require(named)
                let linked = await waitUntil { (try? await model.library.load(entry.id).entry.speakerAssignments) == ["Anna": anna.id] }
                #expect(linked)
            }
        }

        @Test("a name with no clear speaker in the full pass leaves the pass's labels")
        func unclearNameLeavesThePassLabels() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installFullPass([(0, 0.95, "full one", "Speaker 1"), (0.95, 2.9, "full two", "Speaker 2")], gate: gate)
                let model = makeModel()
                try await stopNamedTake(model)

                let entry = try #require(await landedEntry(model))
                let running = await waitUntil { model.livePassStates[entry.id] != nil }
                #expect(running)
                await gate.open()

                let replaced = await waitUntil { (try? await storedTexts(model, entry.id)) == ["full one", "full two"] }
                #expect(replaced)
                let told = await waitUntil { model.exportNotice?.message == AppModel.unplacedLiveNamesMessage(["Anna"]) }
                #expect(told)
                #expect(try await storedSpeakers(model, entry.id) == ["Speaker 1", "Speaker 2"])
                #expect(try await model.library.load(entry.id).entry.speakerAssignments.isEmpty)
            }
        }

        @Test("while the live model loads the take says it is recording, and the note goes once the model has loaded")
        func loadingNoteShowsUntilTheModelIsReady() async throws {
            try await withMocksCleared(.transcriber) {
                let model = makeModel()
                let session = ScriptedLiveSession(holdsStart: true)
                await model.awaitModelListRefresh()
                model.settings.selectedModel = "openai_whisper-tiny"
                model.liveTranscriberOverride = { _ in session }
                try await startMeteredTake(model, source: .systemAudio, seconds: 2)

                let waiting = await waitUntil { model.recording?.liveTextNote == .loading }
                #expect(waiting)
                #expect(model.recording?.hasLiveText == true)
                session.finishLoading()
                let loaded = await waitUntil { model.recording?.liveTextNote == nil }
                #expect(loaded)
                session.push(line(0, "first words"))

                let arrived = await waitUntil { model.liveSegments.count == 1 }
                #expect(arrived)
                #expect(model.recording?.liveTextNote == nil)
                model.cancelLiveMeeting(includingStopping: true)
            }
        }

        @Test("a take whose live text fails still lands the names on the old run's speakers by time")
        func failedLiveTextStillPlacesTheNames() async throws {
            try await withMocksCleared(.transcriber) {
                await installFullPass([(0, 1.9, "run one", "Speaker 1"), (2, 2.9, "run two", "Speaker 2")])
                let model = makeModel()
                let session = ScriptedLiveSession()
                try await startLiveTake(model, session: session)
                session.push(line(0, "first from anna", speaker: "Speaker 2"))
                session.push(line(1, "second from anna", speaker: "Speaker 2"))
                session.push(line(2, "from someone else", speaker: "Speaker 3"))
                await waitUntil { model.liveSegments.count == 3 }
                model.nameLiveSpeaker("Speaker 2", to: "Anna")
                session.push(.failed("the model stopped"))
                await waitUntil { model.liveMeeting?.failed == true }
                model.stopRecordingAndTranscribe()

                let entry = try #require(await landedEntry(model))
                let named = await waitUntil { (try? await storedSpeakers(model, entry.id)) == ["Anna", "Speaker 2"] }
                #expect(named)
                let person = model.peopleController.people.first { $0.name == "Anna" }
                let anna = try #require(person)
                let linked = await waitUntil { (try? await model.library.load(entry.id).entry.speakerAssignments) == ["Anna": anna.id] }
                #expect(linked)
                #expect(model.exportNotice?.message != AppModel.unplacedLiveNamesMessage(["Anna"]))
            }
        }

        @Test("names a take can't place are said once, and no person is made for them")
        func unplacedNamesAreSaid() async throws {
            let model = makeModel()
            let kept = LiveTakeNames(
                segments: [TranscriptSegment(id: 0, start: 0, end: 2, text: "hi", speaker: "Anna")],
                given: ["Anna": nil, "Bruno": nil], me: nil, placeable: false
            )
            let result = Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 2, text: "hi", speaker: "Speaker 1")], language: "en", modelName: "m"
            )
            let placed = await model.placeKeptLiveNames(kept, onto: result)
            #expect(placed.transcript == result)
            #expect(placed.unplaced == ["Anna", "Bruno"])
            #expect(placed.assignment.isEmpty)
            #expect(model.peopleController.people.isEmpty)
            model.noteUnplacedLiveNames(placed.unplaced)
            #expect(model.exportNotice?.message == AppModel.unplacedLiveNamesMessage(["Anna", "Bruno"]))
            #expect(AppModel.unplacedLiveNamesMessage(["Anna", "Bruno"]) == "Couldn't match these names to a speaker: Anna and Bruno")
        }

        @Test("no name lands on the detector's Unknown, and your side's name moves by time when the run has no Me")
        func unknownAndMeEdges() {
            let model = makeModel()
            let live = [
                TranscriptSegment(id: 0, start: 0, end: 4, text: "a", speaker: "Anna"),
                TranscriptSegment(id: 1, start: 4, end: 8, text: "b", speaker: "Bob"),
            ]
            let run = Transcript(
                segments: [
                    TranscriptSegment(id: 0, start: 0, end: 4, text: "a", speaker: "Unknown"),
                    TranscriptSegment(id: 1, start: 4, end: 8, text: "b", speaker: "Speaker 1"),
                ],
                language: "en", modelName: "m"
            )
            #expect(model.liveNameMoves(["Anna", "Bob"], me: "Bob", from: live, onto: run) == ["Speaker 1": "Bob"])
            #expect(!AppModel.canNameLiveSpeaker("Unknown"))
            let styled = LiveTurns.styled(
                [TranscriptSegment(id: 0, start: 0, end: 1, text: "x", speaker: "Unknown"),
                 TranscriptSegment(id: 1, start: 9, end: 10, text: "y", speaker: "Speaker 2")],
                recent: 16, linksNames: true
            ) { _ in .primary }
            #expect(LiveTurns.linkedSpeakers(styled.names) == ["Speaker 2"])
            let plain = LiveTurns.styled([TranscriptSegment(id: 1, start: 0, end: 1, text: "y", speaker: "Speaker 2")], recent: 16) { _ in .primary }
            let unlinked = plain.names.allSatisfy { $0.link == nil }
            #expect(unlinked)
        }

        @Test("typing a name in the panel: the row turns into a field with people under it, arrows pick, and every way out ends it")
        func panelNamingEdit() async throws {
            try await withMocksCleared(.transcriber) {
                let model = makeModel()
                await model.peopleController.addPerson(named: "Anna Ferri")
                await model.peopleController.addPerson(named: "Bruno")
                let session = ScriptedLiveSession()
                try await startLiveTake(model, session: session)
                session.push(line(0, "hello", speaker: "Speaker 2"))
                session.push(line(1, "who knows", speaker: "Unknown"))
                await waitUntil { model.liveSegments.count == 2 }

                #expect(LiveTurnRow.nameMode(row: 0, editing: nil, matches: 0) == .name)
                model.beginLiveNaming("Unknown", row: 1)
                #expect(model.liveNaming == nil)
                model.beginLiveNaming("Speaker 2", row: 0)
                #expect(LiveTurnRow.nameMode(row: 0, editing: model.liveNaming, matches: model.liveNamingMatches.count) == .fieldWithPeople)
                #expect(LiveTurnRow.nameMode(row: 1, editing: model.liveNaming, matches: model.liveNamingMatches.count) == .name)
                #expect(!LiveTranscriptPanelView.follows(atBottom: true, naming: model.liveNaming != nil))
                model.setLiveNamingText("zz")
                #expect(LiveTurnRow.nameMode(row: 0, editing: model.liveNaming, matches: model.liveNamingMatches.count) == .field)
                model.setLiveNamingText("an")
                #expect(model.liveNamingMatches.map(\.name) == ["Anna Ferri"])
                model.moveLiveNamingHighlight(by: 1)
                model.commitLiveNaming()
                #expect(model.liveNaming == nil)
                #expect(LiveTranscriptPanelView.follows(atBottom: true, naming: model.liveNaming != nil))
                #expect(model.liveSegments.first?.speaker == "Anna Ferri")

                let window = FakeKeyWindow()
                let handoff = NamingKeyHandoff(window: window, appIsActive: { false }, keyWindow: { nil }, frontmost: { nil })
                model.liveNamingKeyHandler = { $0 ? handoff.take() : handoff.giveBack() }
                model.beginLiveNaming("Anna Ferri", row: 0)
                #expect(window.isKeyWindow)
                model.setLiveNamingText("Anna")
                model.commitLiveNaming()
                #expect(!window.isKeyWindow)
                model.beginLiveNaming("Anna", row: 0)
                model.endLiveNaming()
                #expect(!window.isKeyWindow)
                model.beginLiveNaming("Anna", row: 0)
                model.cancelLiveMeeting(includingStopping: true)
                #expect(model.liveNaming == nil)
                #expect(!window.isKeyWindow)
            }
        }

        @Test("a panel the user had already clicked into stays key after the edit, and one that wasn't gives the keyboard back")
        func editKeepsWhereTheKeyboardWas() {
            let window = FakeKeyWindow()
            let handoff = NamingKeyHandoff(window: window, appIsActive: { false }, keyWindow: { nil }, frontmost: { nil })
            handoff.take()
            #expect(window.isKeyWindow && window.madeKey == 1)
            handoff.giveBack()
            #expect(!window.isKeyWindow)

            window.isKeyWindow = true
            handoff.take()
            #expect(window.madeKey == 1)
            handoff.giveBack()
            #expect(window.isKeyWindow)
        }

        @Test("outside an edit the panel can be key as before, and ⌘W's close reaches it; a resign ends an edit")
        func panelKeepsItsOwnKeyAndClose() async throws {
            let model = makeModel()
            let panel = FloatingPanel(kind: .utility, contentRect: NSRect(x: 0, y: 0, width: 300, height: 300))
            let observer = LiveTranscriptPanel.takesKeyForNaming(panel, model: model)
            defer { NotificationCenter.default.removeObserver(observer) }
            #expect(model.liveNaming == nil)
            #expect(panel.canBecomeKey)
            #expect(panel.styleMask.contains(.closable))
            let closed = Mutex(false)
            let closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: nil) { _ in
                closed.withLock { $0 = true }
            }
            defer { NotificationCenter.default.removeObserver(closing) }
            panel.performClose(nil)
            let didClose = closed.withLock { $0 }
            #expect(didClose)
            model.liveNaming = LiveNamingEdit(takeID: 1, speaker: "Speaker 2", rowID: 0)
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
            #expect(model.liveNaming == nil)
        }

        @Test("a failed full pass keeps the live transcript")
        func failedPassKeepsTheLiveTranscript() async throws {
            try await withMocksCleared(.transcriber) {
                await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(
                    failure: MockTranscriberFailure(code: .transcriptionFailed, message: "boom")
                ))
                let model = makeModel()
                try await stopLiveTake(model, session: ScriptedLiveSession(), lines: ["keep these words"])

                let entry = try #require(await landedEntry(model))
                let failed = await waitUntil { model.livePassStates[entry.id] == .failed }
                #expect(failed)
                #expect(try await storedTexts(model, entry.id) == ["keep these words"])
            }
        }

        @Test("an edit made while the pass runs stays, and the pass result is dropped")
        func editBeatsThePass() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installMockTranscriber(segments: [(0, 1, "full pass words")], gate: gate)
                let model = makeModel()
                try await stopLiveTake(model, session: ScriptedLiveSession(), lines: ["words before the edit"])

                let entry = try #require(await landedEntry(model))
                let running = await waitUntil { model.livePassStates[entry.id] != nil }
                #expect(running)
                try await model.library.mutateTranscript(for: entry.id) { $0.segments[0].text = "edited by hand" }
                await gate.open()

                let settled = await waitUntil { model.livePassStates[entry.id] == nil && model.runningLivePass == nil }
                #expect(settled)
                #expect(try await storedTexts(model, entry.id) == ["edited by hand"])
                #expect(try await model.library.load(entry.id).entry.holdsLiveText)
                #expect(model.recoveryCheckpointFiles.isEmpty)
            }
        }

        @Test("the chat, the summary and the action items made while the pass runs stay with the full transcript, saved and on screen")
        func passKeepsChatAndAIResults() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installMockTranscriber(segments: [(0, 1, "full pass words")], gate: gate)
                let model = makeModel()
                try await stopLiveTake(model, session: ScriptedLiveSession(), lines: ["live words"])

                let entry = try #require(await landedEntry(model))
                let running = await waitUntil { model.livePassStates[entry.id] != nil }
                #expect(running)
                _ = try await model.openEntry(entry.id)
                model.recordChat(history: [ChatMessage(role: .user, text: "What was decided?")], for: entry.id)
                try await model.library.setSummary(Summary(text: "They agreed on Friday."), for: entry.id)
                try await model.library.setActionItems([ActionItem(task: "Send the minutes")], for: entry.id)
                let asked = await waitUntil { (try? await model.library.load(entry.id).document.transcript.chatHistory?.count) == 1 }
                #expect(asked)
                await gate.open()

                let shown = await waitUntil { model.selectedEntryID == entry.id && model.transcript?.text == "full pass words" }
                #expect(shown)
                let stored = try await model.library.load(entry.id).document.transcript
                #expect(stored.text == "full pass words")
                let onScreen = try #require(model.transcript)
                for kept in [stored, onScreen] {
                    #expect(kept.chatHistory?.map(\.text) == ["What was decided?"])
                    #expect(kept.summary?.text == "They agreed on Friday.")
                    #expect(kept.actionItems?.map(\.task) == ["Send the minutes"])
                }
            }
        }

        @Test("another entry open when the pass lands is left alone, and the take's entry gets the pass")
        func otherOpenEntryIsUntouched() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installMockTranscriber(segments: [(0, 1, "full pass words")], gate: gate)
                let model = makeModel()
                let other = try await model.library.add(
                    transcript: Transcript(
                        segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "another entry")], language: "en", modelName: "m"
                    ),
                    audioSource: nil
                )
                try await stopLiveTake(model, session: ScriptedLiveSession(), lines: ["live words"])

                let landed = await waitUntil { (await model.library.list().count) == 2 }
                #expect(landed)
                let live = await model.library.list().first { $0.id != other.id }
                let entry = try #require(live)
                _ = try await model.openEntry(other.id)
                let running = await waitUntil { model.livePassStates[entry.id] != nil }
                #expect(running)
                await gate.open()

                let replaced = await waitUntil { (try? await storedTexts(model, entry.id)) == ["full pass words"] }
                #expect(replaced)
                #expect(try await storedTexts(model, other.id) == ["another entry"])
                #expect(model.selectedEntryID == other.id)
                #expect(model.transcript?.segments.first?.text == "another entry")
            }
        }

        @Test("the full pass's line names the language check after the decode, and neither count goes back down")
        func passLineNamesTheLanguageCheck() async {
            let model = makeModel()
            let id = "live-pass-entry"
            model.livePassRun = 7
            model.livePassStates[id] = .running(nil)
            let handlers = model.makeLivePassHandlers(for: id, duration: 100, run: 7)

            handlers.onProgress?(50)
            handlers.onProgress?(30)
            await waitUntil { model.livePassStates[id] == .running(0.5) }
            await settle()
            #expect(model.livePassStates[id] == .running(0.5))

            handlers.onStage?(.checkingSignOffs)
            handlers.onProgress?(20)
            await waitUntil { model.livePassStates[id] == .checkingSignOffs(0.2) }
            await settle()
            #expect(model.livePassStates[id] == .checkingSignOffs(0.2))

            handlers.onStage?(.checkingLanguages)
            handlers.onProgress?(10)
            handlers.onProgress?(5)
            await waitUntil { model.livePassStates[id] == .checkingLanguages(0.1) }
            await settle()
            #expect(model.livePassStates[id] == .checkingLanguages(0.1))

            #expect(LivePassLine.text(for: .checkingSignOffs(0.42)) == "Checking the endings… · 42%")
            #expect(LivePassLine.text(for: .checkingSignOffs(nil)) == "Checking the endings…")
            #expect(ParolaAutomationServer.livePassReading(.checkingSignOffs(0.42)) == ("checkingSignOffs", 0.42))

            #expect(LivePassLine.text(for: .checkingLanguages(0.42)) == "Checking for other languages… · 42%")
            #expect(LivePassLine.text(for: .checkingLanguages(nil)) == "Checking for other languages…")
            #expect(ParolaAutomationServer.livePassReading(.checkingLanguages(0.42)) == ("checkingLanguages", 0.42))
        }

        @Test("a take whose mic track is still unfolded keeps its live text and runs no pass")
        func unfoldedMicTrackRunsNoPass() async throws {
            let model = makeModel()
            let live = Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "live words")], language: "en", modelName: "stub"
            )
            let entry = try await model.library.add(transcript: live, audioSource: nil, category: .meeting)
            model.micTrackRecords[entry.id] = MicTrackRecord(
                generation: 0, mic: StoppedMicTrack(file: URL(fileURLWithPath: "/tmp/unfolded-mic.wav"), offset: 0)
            )
            let pass = LivePass(
                entryID: entry.id, options: TranscriptionOptions(model: "openai_whisper-tiny"), snapshot: EntryEdits(),
                live: live, source: .systemAudio, category: .meeting, title: "Call", takeID: 7, audioDuration: 1
            )

            let outcome = try await withCheckedThrowingContinuation { continuation in
                model.recordingOutcomeWaiters.append(RecordingOutcomeWaiter(id: UUID(), takeID: 7, continuation: continuation))
                model.scheduleLivePass(for: entry, pass: pass)
            }

            #expect(outcome == live.text)
            #expect(model.livePassQueue.isEmpty)
            #expect(model.livePassStates[entry.id] == nil)
            #expect(try await storedTexts(model, entry.id) == ["live words"])
        }

        @Test("a live session whose stop never returns doesn't hold the take: the audio is saved and the take lands the old way")
        func parkedStopLandsTheOldWay() async throws {
            try await withMocksCleared(.transcriber) {
                await installMockTranscriber(segments: [(0, 1, "pass first words")])
                let clock = TestClock()
                let model = makeModel(clock: clock)
                try await stopLiveTake(model, session: ScriptedLiveSession(parksOnStop: true), lines: ["live words"])

                let waiting = await waitUntil { clock.sleeperCount > 0 }
                #expect(waiting)
                clock.advance(by: .seconds(15))

                let entry = try #require(await landedEntry(model))
                #expect(try await storedTexts(model, entry.id) == ["pass first words"])
                #expect(model.livePassStates.isEmpty)
                #expect(try await model.library.load(entry.id).document.audioURL != nil)
            }
        }
    }
}

@MainActor
private final class FakeKeyWindow: NamingKeyWindow {
    var isKeyWindow = false
    var madeKey = 0

    func makeKey() {
        madeKey += 1
        isKeyWindow = true
    }

    func resignKey() { isKeyWindow = false }
}
