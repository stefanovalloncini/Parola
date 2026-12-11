import Foundation
import os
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

/// Stands for a disk that stopped answering: every read waits until the test lets them all go.
private final class DiskStall: Sendable {
    private let open = DispatchGroup()
    private let opened = OSAllocatedUnfairLock(initialState: false)

    init() { open.enter() }

    func hold<Value>(_ value: Value) -> Value {
        open.wait()
        return value
    }

    func letGo() {
        guard opened.withLock({ opened in defer { opened = true }; return !opened }) else { return }
        open.leave()
    }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Multi-track conversation in the queue", .serialized)
    struct ConversationQueueTests {

        private func makeModel() async -> AppModel {
            let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("conversation"))
            model.batchExportPresetIDs = []
            model.settings.generatesCardMetadata = false
            await model.pinModel("openai_whisper-tiny")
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
                let model = await makeModel()
                let tracks = try makeTracks()
                defer { try? FileManager.default.removeItem(at: tracks.folder.deletingLastPathComponent()) }

                let job = try await start(model, files: tracks.files)
                let finished = await waitUntil { model.batchTask == nil && model.batchJobs.first?.status == .done }
                #expect(finished)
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
                let model = await makeModel()
                let tracks = try makeTracks()
                defer { try? FileManager.default.removeItem(at: tracks.folder.deletingLastPathComponent()) }
                try Data("not audio".utf8).write(to: tracks.files[1])

                let job = try await start(model, files: tracks.files)
                let failed = await waitUntil { model.batchTask == nil && model.batchJobs.first?.status == .failed }
                #expect(failed)

                #expect(model.batchJobs.count == 1)
                #expect(model.batchJobs.first?.error?.contains("Marco") == true)
                #expect(await log.urls.isEmpty)
                #expect(await model.library.list().isEmpty)
                let folderGone = await waitUntil { !FileManager.default.fileExists(atPath: job.url.deletingLastPathComponent().path) }
                #expect(folderGone)
                model.clearBatch()
            }
        }

        @Test("a conversation cancelled after its mix was written, before it lands, leaves no entry and no scratch folder", .timeLimit(.minutes(1)))
        func cancelAfterTheMixLeavesNothing() async throws {
            try await withMocksCleared(.transcriber) {
                await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(
                    segments: [TranscriptSegmentSeed(start: 0.2, end: 1.8, text: "Welcome to the show.")], durationSeconds: 4
                ))
                let model = await makeModel()
                let tracks = try makeTracks()
                defer { try? FileManager.default.removeItem(at: tracks.folder.deletingLastPathComponent()) }
                let hold = PostProcessHold()
                model.postProcessOperation = { transcript in
                    await hold.arrive()
                    return transcript
                }

                let job = try await start(model, files: tracks.files)
                let held = await waitUntil { await hold.arrived }
                #expect(held)
                #expect(FileManager.default.fileExists(atPath: job.url.path))
                model.cancelBatchJob(job.id)
                await hold.letGo()

                let folderGone = await waitUntil { !FileManager.default.fileExists(atPath: job.url.deletingLastPathComponent().path) }
                #expect(folderGone)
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
                let model = await makeModel()
                let tracks = try makeTracks()
                defer { try? FileManager.default.removeItem(at: tracks.folder.deletingLastPathComponent()) }

                let job = try await start(model, files: tracks.files)
                let trackStarted = await waitUntil { await !log.urls.isEmpty }
                #expect(trackStarted)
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
                let model = await makeModel()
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
        func offerEndsWithTheSeparateRuns() async {
            let model = await makeModel()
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
            let mixdown = AppModel.conversationMixdownURL(title: "Show 2026/11", folder: id, in: model.conversationScratchRoot)
            model.batchJobs = [BatchJob(id: id, url: mixdown, tracks: tracks),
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

        @Test("only a normal launch that owns the app's state sweeps the temporary folder; a sandbox, a test host or a test model never does")
        func sweepRunsOnlyFromANormalLaunch() throws {
            let normal = AppBootstrap(mode: .normal, sideEffects: BootstrapSideEffect.all, filePicker: TestFilePicker())
            let dev = AppBootstrap(mode: .normal, sideEffects: BootstrapSideEffect.dev, filePicker: TestFilePicker())
            let skipped = AppBootstrap(mode: .normal, sideEffects: [], filePicker: TestFilePicker())
            let sandbox = try #require(AppBootstrap.test(from: ["Parola", "--test-mode"]))
            let host = try #require(AppBootstrap.testHost(environment: ["XCTestConfigurationFilePath": ""]))
            let testModeWithEverything = AppBootstrap(mode: .test, sideEffects: BootstrapSideEffect.all, filePicker: TestFilePicker())

            #expect(AppModel.sweepsConversationScratch(normal))
            #expect(AppModel.sweepsConversationScratch(dev))
            for bootstrap in [skipped, sandbox, host, testModeWithEverything] {
                #expect(!AppModel.sweepsConversationScratch(bootstrap))
            }
        }

        @Test("a sweep from another Parola while a conversation's tracks still transcribe leaves its folder, and the sweeping one keeps its own queued job's", .timeLimit(.minutes(1)))
        func sweepLeavesFoldersInUse() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                let log = MockTranscriberLog()
                defer { Task { await gate.open() } }
                await installTwoLines(gate: gate, log: log)
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent("parola-sweep-test-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: temp) }
                let running = await makeModel()
                running.conversationScratchRoot = temp
                let tracks = try makeTracks()
                defer { try? FileManager.default.removeItem(at: tracks.folder.deletingLastPathComponent()) }
                let job = try await start(running, files: tracks.files)
                let trackStarted = await waitUntil { await !log.urls.isEmpty }
                #expect(trackStarted)
                let folder = job.url.deletingLastPathComponent()
                try setAge(3600, of: folder)
                let other = await makeModel()
                other.conversationScratchRoot = temp
                let queuedID = UUID()
                let queued = AppModel.conversationMixdownURL(title: "Earlier", folder: queuedID, in: temp).deletingLastPathComponent()
                try FileManager.default.createDirectory(at: queued, withIntermediateDirectories: true)
                try setAge(3600, of: queued)
                other.batchJobs = [BatchJob(
                    id: queuedID, url: queued.appendingPathComponent("Earlier.m4a"),
                    tracks: tracks.files.map { ConversationTrack(url: $0) }
                )]

                await other.sweepConversationScratch()

                #expect(folder.deletingLastPathComponent().standardizedFileURL == temp.standardizedFileURL)
                #expect(FileManager.default.fileExists(atPath: folder.path))
                #expect(FileManager.default.fileExists(atPath: queued.path))
                await gate.open()
                let finished = await waitUntil { running.batchTask == nil && running.batchJobs.first?.status == .done }
                #expect(finished)
                await running.conversationScratchCleanup?.value
                #expect(await running.library.list().count == 1)
                other.clearBatch()
                running.clearBatch()
            }
        }

        @Test("deleting a finished conversation's row while its entry saves keeps the entry and its audio", .timeLimit(.minutes(1)))
        func deleteWhileTheEntrySaves() async throws {
            try await withMocksCleared(.transcriber) {
                await installTwoLines()
                let model = await makeModel()
                let tracks = try makeTracks()
                defer { try? FileManager.default.removeItem(at: tracks.folder.deletingLastPathComponent()) }
                let hold = PostProcessHold()
                model.beforeLandingSave = { await hold.arrive() }

                let job = try await start(model, files: tracks.files)
                let held = await waitUntil { await hold.arrived }
                #expect(held)
                #expect(model.batchJobs.first?.status == .done)
                model.deleteBatchJobs([job.id])
                await hold.letGo()
                await model.conversationScratchCleanup?.value
                let entries = await model.library.list()

                #expect(entries.count == 1)
                let loaded = try await model.library.load(try #require(entries.first?.id))
                let audio = try #require(loaded.document.audioURL)
                #expect(abs(try TestAudio.read(audio).seconds - 4) < 0.01)
                #expect(!FileManager.default.fileExists(atPath: job.url.deletingLastPathComponent().path))
            }
        }

        @Test("a conversation retried while its cancelled run unwinds runs in a folder of its own, and lands", .timeLimit(.minutes(1)))
        func retryRunsInAFolderOfItsOwn() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                let log = MockTranscriberLog()
                defer { Task { await gate.open() } }
                await installTwoLines(gate: gate, log: log)
                let model = await makeModel()
                let tracks = try makeTracks()
                defer { try? FileManager.default.removeItem(at: tracks.folder.deletingLastPathComponent()) }

                let job = try await start(model, files: tracks.files)
                let trackStarted = await waitUntil { await !log.urls.isEmpty }
                #expect(trackStarted)
                model.cancelBatchJob(job.id)
                model.retryBatchJob(job.id)
                let retried = try #require(model.batchJobs.first)
                await gate.open()

                #expect(retried.url.deletingLastPathComponent() != job.url.deletingLastPathComponent())
                #expect(retried.url.lastPathComponent == job.url.lastPathComponent)
                let finished = await waitUntil { model.batchTask == nil && model.batchJobs.first?.status == .done }
                #expect(finished)
                await model.conversationScratchCleanup?.value
                #expect(await model.library.list().count == 1)
                #expect(!FileManager.default.fileExists(atPath: retried.url.deletingLastPathComponent().path))
                model.clearBatch()
            }
        }

        @Test("a conversation started while a file runs or a take records waits its turn, then runs and lands", .timeLimit(.minutes(1)), arguments: ["file run", "take"])
        func waitsForTheRunInFront(holder: String) async throws {
            try await withMocksCleared(.transcriber) {
                await installTwoLines()
                let model = await makeModel()
                let tracks = try makeTracks()
                defer { try? FileManager.default.removeItem(at: tracks.folder.deletingLastPathComponent()) }
                if holder == "take" { model.installTestTake(source: .microphone) } else { model.fileTranscribeTask = Task {} }

                let job = try await start(model, files: tracks.files)
                #expect(model.batchJobs.isEmpty)
                if holder == "take" { model.endTestTake() } else { model.fileTranscribeTask = nil }
                await model.awaitArrivalDrain()

                let finished = await waitUntil { model.batchTask == nil && model.batchJobs.first?.status == .done }
                #expect(finished)
                #expect(model.batchJobs.map(\.id) == [job.id])
                await model.conversationScratchCleanup?.value
                #expect(await model.library.list().first?.manifest.conversationSpeakers == ["Anna", "Marco"])
                model.clearBatch()
            }
        }

        @Test("when the files' disk doesn't answer, the sheet says so, in Italian too, keeps its files and queues nothing", .timeLimit(.minutes(1)))
        func aDiskThatDoesNotAnswerKeepsTheSheet() async throws {
            try await withMocksCleared(.transcriber) {
                await installTwoLines()
                try await diskStallKeepsTheSheet()
            }
        }

        private func diskStallKeepsTheSheet() async throws {
            let model = AppModel(bootstrap: AppBootstrap(
                mode: .test, library: makeTempLibraryURL("conversation-stall"), defaultsOverride: temporaryDefaults(), sideEffects: [],
                filePicker: TestFilePicker(), fileReadDeadline: .milliseconds(200)
            ))
            await model.pinModel("openai_whisper-tiny")
            let stall = DiskStall()
            let backstop = Task {
                guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
                stall.letGo()
            }
            defer {
                backstop.cancel()
                stall.letGo()
            }
            let files = [URL(fileURLWithPath: "/Volumes/Share/Show/Anna.wav"), URL(fileURLWithPath: "/Volumes/Share/Show/Marco.wav")]
            model.conversationFileReads = ConversationFileReads(links: { stall.hold($0.map(\.path)) }, title: { _ in "Show" })

            model.presentConversationSheet(files: files)
            await model.conversationFilesRead?.value
            #expect(model.conversationDraft?.filesDidNotAnswer == true)
            #expect(model.conversationDraft?.rows.map(\.url) == files)

            model.conversationFileReads = ConversationFileReads(links: { $0.map(\.path) }, title: { _ in stall.hold("Show") })
            model.presentConversationSheet(files: files)
            await model.conversationFilesRead?.value
            #expect(model.conversationDraft?.filesDidNotAnswer == false)
            let job = await model.startConversation()

            #expect(job == nil)
            #expect(model.batchJobs.isEmpty)
            #expect(model.conversationDraft?.rows.map(\.url) == files)
            #expect(model.conversationDraft?.filesDidNotAnswer == true)
            #expect(model.conversationDraft?.isStarting == false)
            let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
            let italian = try #require(Bundle(path: path))
            #expect(AppModel.conversationFilesDidNotAnswerText(bundle: italian).hasPrefix("Il disco con questi file non risponde."))
        }

        @Test("a start waiting on the title queues nothing when a link read landing meanwhile finds the same file twice", .timeLimit(.minutes(1)))
        func aLinkReadDuringTheTitleReadStopsTheStart() async throws {
            try await withMocksCleared(.transcriber) {
                await installTwoLines()
                try await sameFileFoundWhileStarting()
            }
        }

        private func sameFileFoundWhileStarting() async throws {
            let model = await makeModel()
            let links = DiskStall()
            let title = DiskStall()
            defer {
                links.letGo()
                title.letGo()
            }
            let files = [URL(fileURLWithPath: "/Volumes/Share/Show/Anna.wav"), URL(fileURLWithPath: "/Volumes/Share/Show/Anna again.wav")]
            model.conversationFileReads = ConversationFileReads(
                links: { urls in links.hold(urls.map { _ in "/Volumes/Share/Show/Anna.wav" }) }, title: { _ in title.hold("Show") }
            )

            model.presentConversationSheet(files: files)
            let starting = Task { await model.startConversation() }
            let waiting = await waitUntil { model.conversationDraft?.isStarting == true }
            #expect(waiting)
            links.letGo()
            await model.conversationFilesRead?.value
            #expect(model.conversationDraft?.problem == .sameFile("Anna.wav"))
            title.letGo()
            let job = await starting.value

            #expect(job == nil)
            #expect(model.batchJobs.isEmpty)
            #expect(model.conversationDraft?.isStarting == false)
            #expect(model.conversationDraft?.rows.map(\.url) == files)
        }

        @Test("a conversation waiting behind a file run says so, as one behind a take does, and a quit keeps it as a held job")
        func aWaitingConversationSurvivesAQuit() async throws {
            let library = makeTempLibraryURL("conversation-deferred")
            let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: library)
            await model.pinModel("openai_whisper-tiny")
            model.fileTranscribeTask = Task {}
            let files = [URL(fileURLWithPath: "/tmp/Show/Anna.wav"), URL(fileURLWithPath: "/tmp/Show/Marco.wav")]

            model.presentConversationSheet(files: files)
            await model.conversationFilesRead?.value
            let job = try #require(await model.startConversation())
            #expect(model.batchJobs.isEmpty)
            #expect(model.exportNotice?.message == "Starts when the current transcription ends.")

            let relaunched = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: library)
            relaunched.restoreBatchQueue()
            let restored = try #require(relaunched.batchJobs.first)
            #expect(relaunched.batchJobs.map(\.tracks) == [job.tracks])
            #expect(restored.status == .pending)
            #expect(relaunched.heldBatchJobIDs == [restored.id])
            #expect(relaunched.batchConversations[restored.id]?.title == "Show")
        }

        @Test("the sheet tells the same file apart under a link once its files are read off the main thread")
        func sheetReadsLinks() async throws {
            let tracks = try makeTracks()
            defer { try? FileManager.default.removeItem(at: tracks.folder.deletingLastPathComponent()) }
            let link = tracks.folder.appendingPathComponent("Anna again.wav")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tracks.files[0])
            let model = await makeModel()

            model.presentConversationSheet(files: [tracks.files[0], link])
            await model.conversationFilesRead?.value

            #expect(model.conversationDraft?.problem == .sameFile("Anna.wav"))
        }

        @Test("a track moves up and down the sheet's list, as VoiceOver's Move Up and Move Down do")
        func tracksMove() async {
            let model = await makeModel()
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

        @Test("Transcribe Again on an entry made from tracks says it runs the mixed audio and the files' speaker names go, for one entry or several, in Italian too")
        func transcribeAgainSaysItUsesTheMix() throws {
            let ask = RetranscribeAsk(modelName: "m", language: nil, choiceLabel: "Model", substituteModelLabel: nil, fromTracks: true)
            let single = ContentSheetsModifier.retranscribeMessage(for: ask)
            #expect(single.contains("mixed audio") && single.contains("speaker names") && !single.contains("from scratch"))
            let plain = RetranscribeAsk(modelName: "m", language: nil, choiceLabel: "Model", substituteModelLabel: nil)
            #expect(!ContentSheetsModifier.retranscribeMessage(for: plain).contains("mixed audio"))
            let bulk = BulkRetranscribeAsk(entryIDs: ["a", "b"], skipped: 0, modelLabel: "Model", fromTracks: true)
            let several = LibrarySelectionAlerts.retranscribeMessage(for: bulk)
            #expect(several.contains("Those made from one file per speaker") && !several.contains("from scratch"))
            let one = BulkRetranscribeAsk(entryIDs: ["a"], skipped: 0, modelLabel: "Model", fromTracks: true)
            #expect(LibrarySelectionAlerts.retranscribeMessage(for: one).contains(ContentSheetsModifier.fromTracksNote()))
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
