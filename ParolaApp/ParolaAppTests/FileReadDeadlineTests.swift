import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

extension TranscriberMockSuites {
    @MainActor
    @Suite("File read deadline", .serialized)
    struct FileReadDeadlineTests {

        private func makeModel(fileReadDeadline: Duration = FileReadDeadline.header) -> AppModel {
            let bootstrap = AppBootstrap(
                mode: .test,
                library: makeTempLibraryURL("file-read-deadline"),
                defaultsOverride: temporaryDefaults(),
                sideEffects: [],
                filePicker: TestFilePicker(),
                clock: ContinuousClock(),
                fileReadDeadline: fileReadDeadline
            )
            return AppModel(bootstrap: bootstrap)
        }

        private func waitUntil(timeoutMs: Int = 15_000, _ condition: @MainActor () -> Bool) async -> Bool {
            var elapsed = 0
            while elapsed < timeoutMs {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(15))
                elapsed += 15
            }
            return condition()
        }

        /// A FIFO with no writer parks `open()` the way a TCC-denied folder or a stalled share does.
        @Test("a file that never opens ends the run instead of preparing forever")
        func wedgedOpenFailsTheRun() async throws {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("parola-app-fileread-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let wedged = dir.appendingPathComponent("wedged.m4a")
            #expect(mkfifo(wedged.path, 0o644) == 0, "could not create the FIFO the test needs")
            defer {
                FIFOFixture.release(wedged)
                try? FileManager.default.removeItem(at: dir)
            }

            try await withMocksCleared(.transcriber) {
                await MockTranscriberRegistry.shared.clear()
                await MockTranscriberRegistry.shared.install(
                    engineID: nil,
                    response: MockTranscriberResponse(
                        segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "never reached")]
                    )
                )

                let model = makeModel(fileReadDeadline: .milliseconds(200))
                model.transcribe(fileURL: wedged)

                let failed = await waitUntil(timeoutMs: 5_000) {
                    if case .failed = model.phase { return true }
                    return false
                }
                #expect(failed, "the run should stop waiting on a file that never opens")
                guard case .failed(let message) = model.phase else { return }
                #expect(message == "Parola couldn't read wedged.m4a in time.")
                #expect(model.failedFileURL == wedged)
            }
        }

        @Test("a batch import hashes against each file's own budget, not the one a single open waits on")
        func batchImportIgnoresTheHeaderBudget() async throws {
            let bootstrap = AppBootstrap(
                mode: .test,
                library: makeTempLibraryURL("file-read-deadline-batch"),
                defaultsOverride: temporaryDefaults(),
                sideEffects: [],
                filePicker: TestFilePicker(),
                enabledFeaturesOverride: Set(ParolaFeature.allCases),
                fileReadDeadline: .zero
            )
            let model = AppModel(bootstrap: bootstrap)
            let known = FileManager.default.temporaryDirectory
                .appendingPathComponent("parola-budget-\(UUID().uuidString).wav")
            try Data(repeating: 7, count: 4 << 20).write(to: known)
            defer { try? FileManager.default.removeItem(at: known) }
            _ = try await model.library.add(
                transcript: Transcript(
                    segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "already here")],
                    language: "en",
                    modelName: "stub"
                ),
                audioSource: known,
                category: .transcription
            )

            model.importBatchFiles([known])
            await model.awaitBatchImport()

            #expect(model.batchDuplicatesSkipped == 1)
            #expect(model.batchJobs.isEmpty)
        }

        @Test("the failure names the file and says the read ran out of time")
        func timeoutMessageNamesTheFile() {
            let message = AppModel.transcriptionFailureMessage(
                for: ParolaError.fileReadTimedOut(name: "New Recording 129.m4a")
            )
            #expect(message == "Parola couldn't read New Recording 129.m4a in time.")
        }

        @Test("a read macOS held back names the folder and where access is given")
        func refusedMessageNamesTheFolder() {
            let message = AppModel.transcriptionFailureMessage(
                for: ParolaError.fileAccessNotAllowed(name: "New Recording 129.m4a", folder: .downloads)
            )
            #expect(message == "Parola wasn't allowed to read New Recording 129.m4a. Let it use your Downloads folder in System Settings → Privacy & Security → Files & Folders, then try again.")
        }
    }
}
