import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// Holds a run's post-process until the test lets it go.
private actor PostProcessHold {
    private(set) var arrived = false
    private var waiting: CheckedContinuation<Void, Never>?
    private var open = false

    func arrive() async {
        arrived = true
        guard !open else { return }
        await withCheckedContinuation { waiting = $0 }
    }

    func letGo() {
        open = true
        waiting?.resume()
        waiting = nil
    }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Multi-track conversation in the queue", .serialized)
    struct ConversationQueueTests {

        private func makeModel() -> AppModel {
            let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("conversation"))
            model.batchExportPresetIDs = []
            model.generatesCardMetadata = false
            model.selectedModel = "openai_whisper-tiny"
            return model
        }

        /// Anna speaks for the first two seconds and Marco for the next two, each on a microphone of their own, in a folder named for the episode.
        private func makeTracks() throws -> (folder: URL, files: [URL]) {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("parola-conversation-test-\(UUID().uuidString)", isDirectory: true)
                .appendingPathComponent("Episode 12", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let voice = TestAudio.sine(seconds: 2, hz: 220, amplitude: 0.3)
            let quiet = [Float](repeating: 0, count: voice.count)
            let anna = try TestAudio.write(channels: [voice + quiet], to: folder.appendingPathComponent("Anna.wav"))
            let marco = try TestAudio.write(channels: [quiet + voice], to: folder.appendingPathComponent("Marco.wav"))
            return (folder, [anna, marco])
        }

        private func start(_ model: AppModel, files: [URL]) async throws -> BatchJob {
            model.presentConversationSheet(files: files)
            return try #require(await model.startConversation())
        }

        private func installTwoLines(gate: MockTranscriberGate? = nil, log: MockTranscriberLog? = nil) async {
            await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(
                segments: [
                    TranscriptSegmentSeed(start: 0.2, end: 1.8, text: "Welcome to the show."),
                    TranscriptSegmentSeed(start: 2.2, end: 3.8, text: "Glad to be here."),
                ],
                durationSeconds: 4, gate: gate, log: log
            ))
        }

        private func setAge(_ seconds: TimeInterval, of folder: URL) throws {
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-seconds)], ofItemAtPath: folder.path)
        }

        @Test("a conversation lands as one entry titled after its folder, every line under its speaker, its mix as the audio, and its scratch folder goes", .timeLimit(.minutes(1)))
        func landsAsOneEntry() async throws {
            try await withMocksCleared(.transcriber) {
                await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(
                    segments: [
                        TranscriptSegmentSeed(start: 0.2, end: 1.8, text: "Welcome to the show."),
                        TranscriptSegmentSeed(start: 2.2, end: 3.8, text: "Glad to be here."),
                    ],
                    durationSeconds: 4
                ))
                let model = makeModel()
                let tracks = try makeTracks()
                defer { try? FileManager.default.removeItem(at: tracks.folder.deletingLastPathComponent()) }

                let job = try await start(model, files: tracks.files)
                #expect(await waitUntil { model.batchTask == nil && model.batchJobs.first?.status == .done })
                await model.conversationScratchCleanup?.value
                let entries = await model.library.list()
                let loaded = try await model.library.load(try #require(entries.first?.id))

                #expect(model.batchJobs.count == 1)
                #expect(entries.count == 1)
                #expect(entries.first?.title == "Episode 12")
                #expect(entries.first?.manifest.conversationSpeakers == ["Anna", "Marco"])
                #expect(loaded.document.transcript.segments.map(\.speaker) == ["Anna", "Marco"])
                #expect(loaded.document.transcript.segments.map(\.text) == ["Welcome to the show.", "Glad to be here."])
                let audio = try #require(loaded.document.audioURL)
                let seconds = try TestAudio.read(audio).seconds
                #expect(abs(seconds - 4) < 0.01)
                #expect(!FileManager.default.fileExists(atPath: job.url.deletingLastPathComponent().path))
                model.clearBatch()
            }
        }

        @Test("a track the mix can't read fails the one job before anything runs, names that track, and leaves no entry and no scratch folder", .timeLimit(.minutes(1)))
        func failingTrackLeavesNothing() async throws {
            try await withMocksCleared(.transcriber) {
                let log = MockTranscriberLog()
                await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(
                    segments: [TranscriptSegmentSeed(start: 0.2, end: 1.8, text: "Welcome to the show.")], durationSeconds: 4, log: log
                ))
                let model = makeModel()
                let tracks = try makeTracks()
                defer { try? FileManager.default.removeItem(at: tracks.folder.deletingLastPathComponent()) }
                try Data("not audio".utf8).write(to: tracks.files[1])

                let job = try await start(model, files: tracks.files)
                #expect(await waitUntil { model.batchTask == nil && model.batchJobs.first?.status == .failed })

                #expect(model.batchJobs.count == 1)
                #expect(model.batchJobs.first?.error?.contains("Marco") == true)
                #expect(await log.urls.isEmpty)
                #expect(await model.library.list().isEmpty)
                #expect(await waitUntil { !FileManager.default.fileExists(atPath: job.url.deletingLastPathComponent().path) })
                model.clearBatch()
            }
        }

        @Test("a conversation cancelled after its mix was written, before it lands, leaves no entry and no scratch folder", .timeLimit(.minutes(1)))
        func cancelAfterTheMixLeavesNothing() async throws {
            try await withMocksCleared(.transcriber) {
                await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(
                    segments: [TranscriptSegmentSeed(start: 0.2, end: 1.8, text: "Welcome to the show.")], durationSeconds: 4
                ))
                let model = makeModel()
                let tracks = try makeTracks()
                defer { try? FileManager.default.removeItem(at: tracks.folder.deletingLastPathComponent()) }
                let hold = PostProcessHold()
                model.postProcessOperation = { transcript in
                    await hold.arrive()
                    return transcript
                }

                let job = try await start(model, files: tracks.files)
                #expect(await waitUntil { await hold.arrived })
                #expect(FileManager.default.fileExists(atPath: job.url.path))
                model.cancelBatchJob(job.id)
                await hold.letGo()

                #expect(await waitUntil { !FileManager.default.fileExists(atPath: job.url.deletingLastPathComponent().path) })
                #expect(model.batchJobs.first?.status == .cancelled)
                #expect(await model.library.list().isEmpty)
                model.clearBatch()
            }
        }

        @Test("cancelling a conversation while a track runs stops it with no entry", .timeLimit(.minutes(1)))
        func cancelLeavesNothing() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                let log = MockTranscriberLog()
                defer { Task { await gate.open() } }
                await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(
                    segments: [TranscriptSegmentSeed(start: 0.2, end: 1.8, text: "Welcome to the show.")], gate: gate, log: log
                ))
                let model = makeModel()
                let tracks = try makeTracks()
                defer { try? FileManager.default.removeItem(at: tracks.folder.deletingLastPathComponent()) }

                let job = try await start(model, files: tracks.files)
                #expect(await waitUntil { await !log.urls.isEmpty })
                model.cancelBatchJob(job.id)

                #expect(model.batchJobs.first?.status == .cancelled)
                #expect(model.batchTask == nil)
                #expect(await model.library.list().isEmpty)
                model.clearBatch()
            }
        }

        @Test("Combine takes the files' separate runs off the queue, and the sheet won't start with a name missing or repeated", .timeLimit(.minutes(1)))
        func combineReplacesTheSeparateRuns() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                defer { Task { await gate.open() } }
                await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(gate: gate))
                let model = makeModel()
                let files = [URL(fileURLWithPath: "/tmp/Show/Anna.wav"), URL(fileURLWithPath: "/tmp/Show/Marco.wav")]
                model.batchJobs = files.map { BatchJob(url: $0) }
                model.offerConversation(for: files)
                #expect(model.offeredConversationFiles == files)

                model.combineOfferedFiles()
                model.conversationDraft?.rows[1].speaker = " anna "
                #expect(model.conversationDraft?.problem == .sameName("anna"))
                #expect(await model.startConversation() == nil)
                model.conversationDraft?.rows[1].speaker = ""
                #expect(model.conversationDraft?.problem == .unnamed)
                model.conversationDraft?.rows[1].speaker = "Marco"
                let job = try #require(await model.startConversation())

                #expect(model.conversationDraft == nil)
                #expect(model.batchJobs.map(\.id) == [job.id])
                #expect(job.tracks?.map(\.speaker) == ["Anna", "Marco"])
                #expect(job.displayName == "Show")
                #expect(model.offeredConversationFiles == nil)
                model.clearBatch()
            }
        }

        @Test("the Combine offer goes once the separate runs are no longer waiting or running")
        func offerEndsWithTheSeparateRuns() {
            let model = makeModel()
            let files = [URL(fileURLWithPath: "/tmp/Show/Anna.wav"), URL(fileURLWithPath: "/tmp/Show/Marco.wav")]
            model.batchJobs = files.map { BatchJob(url: $0) }
            model.offerConversation(for: files)
            #expect(model.offeredConversationFiles == files)

            model.batchJobs = files.map { BatchJob(url: $0, status: .done) }

            #expect(model.offeredConversationFiles == nil)
        }

        @Test("a queued conversation survives a quit: its tracks, model and language come back, waiting for Resume, and an old queue file still loads")
        func conversationSurvivesAQuit() throws {
            let library = makeTempLibraryURL("conversation-quit")
            let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: library)
            let id = UUID()
            let tracks = [ConversationTrack(url: URL(fileURLWithPath: "/tmp/Show/Anna.wav"), speaker: "Anna"),
                          ConversationTrack(url: URL(fileURLWithPath: "/tmp/Show/Marco.wav"), speaker: "Marco")]
            model.batchConversations[id] = ConversationRun(model: "openai_whisper-small", language: "it", title: "Show 2026/11")
            model.batchJobs = [BatchJob(id: id, url: AppModel.conversationMixdownURL(title: "Show 2026/11", folder: id), tracks: tracks),
                               BatchJob(url: URL(fileURLWithPath: "/tmp/Show/intro.wav"))]

            let relaunched = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: library)
            relaunched.restoreBatchQueue()

            #expect(relaunched.batchJobs.count == 2)
            let conversation = try #require(relaunched.batchJobs.first)
            #expect(conversation.tracks == tracks)
            #expect(conversation.status == .pending)
            #expect(relaunched.batchConversations[conversation.id] == ConversationRun(model: "openai_whisper-small", language: "it", title: "Show 2026/11"))
            #expect(conversation.url.lastPathComponent == "Show 2026-11.m4a")
            #expect(conversation.url.deletingLastPathComponent().lastPathComponent == "parola-conversation-\(conversation.id.uuidString)")
            #expect(relaunched.batchJobs.last?.tracks == nil)

            try JSONEncoder().encode([URL(fileURLWithPath: "/tmp/old.wav")]).write(to: relaunched.batchQueueFileURL)
            let older = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: library)
            older.restoreBatchQueue()
            #expect(older.batchJobs.map(\.url) == [URL(fileURLWithPath: "/tmp/old.wav")])
        }

        @Test("at launch a conversation scratch folder left quiet for ten minutes goes; a fresh one, a queued job's, and the CLI's stay")
        func launchSweep() throws {
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("parola-sweep-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: temp) }
            func folder(_ name: String, age: TimeInterval) throws -> URL {
                let url = temp.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                let file = url.appendingPathComponent("Show.m4a")
                try Data("mix".utf8).write(to: file)
                let date = Date().addingTimeInterval(-age)
                for item in [file, url] { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: item.path) }
                return url
            }
            let stale = try folder("parola-conversation-\(UUID().uuidString)", age: 3600)
            _ = try folder("parola-conversation-\(UUID().uuidString)", age: 10)
            let queued = try folder("parola-conversation-\(UUID().uuidString)", age: 3600)
            _ = try folder("parola-cli-conversation-\(UUID().uuidString)", age: 3600)

            let found = AppModel.staleConversationFolders(in: temp, now: Date(), keeping: [queued.lastPathComponent])

            #expect(found.map(\.lastPathComponent) == [stale.lastPathComponent])
        }

        @Test("the sheet tells the same file apart under a link once its files are read off the main thread")
        func sheetReadsLinks() async throws {
            let tracks = try makeTracks()
            defer { try? FileManager.default.removeItem(at: tracks.folder.deletingLastPathComponent()) }
            let link = tracks.folder.appendingPathComponent("Anna again.wav")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tracks.files[0])
            let model = makeModel()

            model.presentConversationSheet(files: [tracks.files[0], link])
            await model.conversationFilesRead?.value

            #expect(model.conversationDraft?.problem == .sameFile("Anna.wav"))
        }

        @Test("a track moves up and down the sheet's list, as VoiceOver's Move Up and Move Down do")
        func tracksMove() {
            let model = makeModel()
            let files = ["A", "B", "C"].map { URL(fileURLWithPath: "/tmp/Show/\($0).wav") }
            model.presentConversationSheet(files: files)
            let rows = model.conversationDraft?.rows ?? []

            model.moveConversationTrack(rows[2].id, by: -1)
            #expect(model.conversationDraft?.rows.map(\.speaker) == ["A", "C", "B"])
            model.moveConversationTrack(rows[0].id, by: -1)
            #expect(model.conversationDraft?.rows.map(\.speaker) == ["A", "C", "B"])
            model.moveConversationTrack(rows[0].id, by: 1)
            #expect(model.conversationDraft?.rows.map(\.speaker) == ["C", "A", "B"])
        }

        @Test("Transcribe Again on an entry made from tracks says it runs the mixed audio and works the speakers out again, in Italian too")
        func transcribeAgainSaysItUsesTheMix() throws {
            let ask = RetranscribeAsk(modelName: "m", language: nil, choiceLabel: "Model", substituteModelLabel: nil, fromTracks: true)
            #expect(ContentSheetsModifier.retranscribeMessage(for: ask).contains("mixed audio"))
            let plain = RetranscribeAsk(modelName: "m", language: nil, choiceLabel: "Model", substituteModelLabel: nil)
            #expect(!ContentSheetsModifier.retranscribeMessage(for: plain).contains("mixed audio"))
            let bulk = BulkRetranscribeAsk(entryIDs: ["a", "b"], skipped: 0, modelLabel: "Model", fromTracks: true)
            #expect(LibrarySelectionAlerts.retranscribeMessage(for: bulk).contains("mixed audio"))
            let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
            let italian = try #require(Bundle(path: path))
            #expect(ContentSheetsModifier.fromTracksNote(bundle: italian).contains("audio unito"))
        }

        @Test("a conversation's row says when it mixes the tracks, in Italian too")
        func mixingLabel() throws {
            #expect(BatchJobStatus.text(status: .transcribing, progress: 0.97, error: nil, segmentCount: 0, check: .mixing)
                .hasPrefix("Mixing the tracks"))
            let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
            let italian = try #require(Bundle(path: path))
            #expect(String(localized: "Mixing the tracks…", bundle: italian) == "Unione delle tracce…")
        }
    }
}
