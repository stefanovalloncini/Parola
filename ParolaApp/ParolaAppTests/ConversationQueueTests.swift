import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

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

        private func start(_ model: AppModel, files: [URL]) throws -> BatchJob {
            model.presentConversationSheet(files: files)
            return try #require(model.startConversation())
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

                let job = try start(model, files: tracks.files)
                #expect(await waitUntil { model.batchTask == nil && model.batchJobs.first?.status == .done })
                await model.conversationScratchCleanup?.value
                let entries = await model.library.list()
                let loaded = try await model.library.load(try #require(entries.first?.id))

                #expect(model.batchJobs.count == 1)
                #expect(entries.count == 1)
                #expect(entries.first?.title == "Episode 12")
                #expect(loaded.document.transcript.segments.map(\.speaker) == ["Anna", "Marco"])
                #expect(loaded.document.transcript.segments.map(\.text) == ["Welcome to the show.", "Glad to be here."])
                let audio = try #require(loaded.document.audioURL)
                let seconds = try TestAudio.read(audio).seconds
                #expect(abs(seconds - 4) < 0.01)
                #expect(!FileManager.default.fileExists(atPath: job.url.deletingLastPathComponent().path))
                model.clearBatch()
            }
        }

        @Test("a track that fails fails the one job, names that track, and leaves no entry and no scratch folder", .timeLimit(.minutes(1)))
        func failingTrackLeavesNothing() async throws {
            try await withMocksCleared(.transcriber) {
                await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(
                    failure: MockTranscriberFailure(code: .transcriptionFailed, message: "the engine gave up")
                ))
                let model = makeModel()
                let tracks = try makeTracks()
                defer { try? FileManager.default.removeItem(at: tracks.folder.deletingLastPathComponent()) }

                let job = try start(model, files: tracks.files)
                #expect(await waitUntil { model.batchTask == nil && model.batchJobs.first?.status == .failed })

                #expect(model.batchJobs.count == 1)
                #expect(model.batchJobs.first?.error?.contains("Anna") == true)
                #expect(await model.library.list().isEmpty)
                #expect(!FileManager.default.fileExists(atPath: job.url.deletingLastPathComponent().path))
                model.clearBatch()
            }
        }

        @Test("cancelling a running conversation stops it with no entry and no scratch folder", .timeLimit(.minutes(1)))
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

                let job = try start(model, files: tracks.files)
                #expect(await waitUntil { await !log.urls.isEmpty })
                model.cancelBatchJob(job.id)

                #expect(model.batchJobs.first?.status == .cancelled)
                #expect(model.batchTask == nil)
                #expect(await model.library.list().isEmpty)
                #expect(!FileManager.default.fileExists(atPath: job.url.deletingLastPathComponent().path))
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
                #expect(model.startConversation() == nil)
                model.conversationDraft?.rows[1].speaker = ""
                #expect(model.conversationDraft?.problem == .unnamed)
                model.conversationDraft?.rows[1].speaker = "Marco"
                let job = try #require(model.startConversation())

                #expect(model.conversationDraft == nil)
                #expect(model.batchJobs.map(\.id) == [job.id])
                #expect(job.tracks?.map(\.speaker) == ["Anna", "Marco"])
                #expect(job.displayName == "Show")
                #expect(model.offeredConversationFiles == nil)
                model.clearBatch()
            }
        }
    }
}
