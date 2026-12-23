import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

extension TranscriberMockSuites {
    @MainActor
    @Suite("A model that doesn't load", .serialized)
    struct ModelLoadFailureTests {
        private static let tiny = "openai_whisper-tiny"

        private func makeModel() -> AppModel {
            AppModel(bootstrap: AppBootstrap(
                mode: .test, library: makeTempLibraryURL("model-load"), defaultsOverride: temporaryDefaults(), sideEffects: [],
                filePicker: TestFilePicker(), clock: ContinuousClock()
            ))
        }

        @Test("a take whose model doesn't load is worded and offers Download Again, which deletes the model and fetches it again",
              .timeLimit(.minutes(1)))
        func downloadAgainReplacesTheModel() async throws {
            try await withMocksCleared(.transcriber) {
                await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(
                    failure: MockTranscriberFailure(code: .modelLoadFailed, message: Self.tiny)
                ))
                let model = makeModel()
                let wav = try makeTakeWAV("model-load")
                defer { try? FileManager.default.removeItem(at: wav) }

                model.installTestTake(source: .microphone, liveSource: StubSource(url: wav))
                model.stopRecordingAndTranscribe()
                let broken = await waitUntil { model.recording?.brokenModel != nil }
                #expect(broken)
                #expect(model.recording?.brokenModel == Self.tiny)
                let worded = FailureText.message(for: ParolaError.modelLoadFailed(Self.tiny, underlying: ""))
                if case .failed(let message) = model.recording?.state {
                    #expect(message.hasPrefix(worded))
                    #expect(!message.contains("damaged."), "Core's text stays out of the sentence")
                } else {
                    Issue.record("the take didn't fail")
                }

                let root = FileManager.default.temporaryDirectory.appendingPathComponent("model-load-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: root) }
                let store = ModelStore(modelsDirectory: root)
                let installed = store.installedURL(for: Self.tiny)
                try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
                try Data(repeating: 1, count: 64).write(to: installed.appendingPathComponent("weights.bin"))
                let fetched = OSAllocatedUnfairLock<[String]>(initialState: [])
                let unusableFirst = OSAllocatedUnfairLock(initialState: false)
                model.modelDownloadOperation = { name, _ in
                    unusableFirst.withLock { $0 = !store.isInstalled(name) && FileManager.default.fileExists(atPath: installed.path) }
                    fetched.withLock { $0.append(name) }
                }

                await model.downloadModelAgain(Self.tiny, in: store).value
                let started = await waitUntil { !fetched.withLock { $0 }.isEmpty }
                let names = fetched.withLock { $0 }
                let heldBack = unusableFirst.withLock { $0 }
                #expect(started)
                #expect(names == [Self.tiny])
                #expect(heldBack, "the model reads as not installed before the download starts, and its files wait to be checked")
            }
        }
    }
}
