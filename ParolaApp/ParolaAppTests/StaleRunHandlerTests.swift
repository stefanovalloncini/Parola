import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

extension TranscriberMockSuites {
    @MainActor
    @Suite("Handlers from an abandoned run", .serialized)
    struct StaleRunHandlerTests {

        private func makeModel() -> AppModel {
            let bootstrap = AppBootstrap(
                mode: .test,
                library: makeTempLibraryURL("stale-run"),
                defaultsOverride: temporaryDefaults(),
                sideEffects: [],
                filePicker: TestFilePicker(),
                clock: ContinuousClock()
            )
            return AppModel(bootstrap: bootstrap)
        }

        private func makeWAV() throws -> URL {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("parola-stale-run-\(UUID().uuidString).wav")
            try TestAudio.silence().write(to: url)
            return url
        }

        private func waitUntil(timeoutMs: Int = 10_000, _ condition: @MainActor () -> Bool) async -> Bool {
            var elapsed = 0
            while elapsed < timeoutMs {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(15))
                elapsed += 15
            }
            return condition()
        }

        /// The engine of an abandoned run can keep emitting; the pane belongs to whoever holds the
        /// current generation.
        @Test("a zombie run's partials, progress and stage never reach the pane")
        func staleHandlersAreDropped() async throws {
            let wav = try makeWAV()
            defer { try? FileManager.default.removeItem(at: wav) }
            try await withMocksCleared(.transcriber) {
                await MockTranscriberRegistry.shared.clear()
                await MockTranscriberRegistry.shared.install(
                    engineID: nil,
                    response: MockTranscriberResponse(
                        segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "the run's own words")]
                    )
                )

                let model = makeModel()
                let zombieToken = model.fileRunGeneration
                let zombiePartial = model.makeFilePartialHandler(runToken: zombieToken)
                let zombieProgress = model.makeFileProgressHandler(runToken: zombieToken)
                let zombieStage = model.makeFileStageHandler(fileURL: wav, runToken: zombieToken)

                model.transcribe(fileURL: wav)
                let finished = await waitUntil { model.phase == .ready }
                #expect(finished)
                #expect(model.fileRunGeneration != zombieToken)

                model.mediaDurationSeconds = 100
                model.liveRun.partial = "the live run's text"
                zombiePartial("zombie text")
                zombieProgress(50)
                zombieStage(.transcribing)
                try await Task.sleep(for: .milliseconds(200))

                #expect(model.liveRun.partial == "the live run's text")
                #expect(model.fileTranscribeFraction == nil)
                #expect(model.fileTranscribeStage == nil)
                #expect(model.phase == .ready)
            }
        }

        @Test("the live run's handlers still write")
        func liveHandlersStillWrite() async throws {
            let model = makeModel()
            let token = model.fileRunGeneration
            model.mediaDurationSeconds = 100
            model.makeFilePartialHandler(runToken: token)("live text")
            model.makeFileProgressHandler(runToken: token)(50)

            let landed = await waitUntil {
                model.liveRun.partial == "live text" && model.fileTranscribeFraction == 0.5
            }
            #expect(landed)
        }
    }
}
