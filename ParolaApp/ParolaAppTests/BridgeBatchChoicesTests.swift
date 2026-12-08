import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

extension TranscriberMockSuites {
    @MainActor
    @Suite("Per-file choices on the bridge's batch commands", .serialized)
    struct BridgeBatchChoicesTests {
        private static let whisperBase = "openai_whisper-base"

        private struct Rig {
            let model: AppModel
            let server: ParolaAutomationServer
            let folder: URL
        }

        private func makeRig(_ label: String) throws -> Rig {
            let model = CloudRuns.makeModel(label)
            model.automationConsent.asker = { _, answer in
                answer(.allow)
                return {}
            }
            model.availableModels = [CloudRuns.appleSpeech, Self.whisperBase].map {
                ModelInfo(name: $0, label: "", approximateSizeBytes: nil, isMultilingual: true, isInstalled: true)
            }
            return Rig(model: model, server: try ParolaAutomationServer(model: model), folder: try CloudRuns.folder(label))
        }

        private func startBatch(_ rig: Rig, _ files: [URL], _ choices: [String: AutomationValue]) async -> AutomationResponse {
            var args = choices
            args["paths"] = .array(files.map { .string($0.path) })
            return await rig.server.dispatch(id: "b", cmd: "startBatch", args: AutomationArgs(args))
        }

        private func jobFields(_ rig: Rig) async -> [[String: AutomationValue]] {
            let reply = await rig.server.dispatch(id: "j", cmd: "getBatchJobs", args: AutomationArgs())
            guard case .array(let jobs)? = reply.result else { return [] }
            return jobs.compactMap { job in
                guard case .object(let fields) = job else { return nil }
                return fields
            }
        }

        @Test("a language travels with the call's files and leaves the language setting alone")
        func languageStaysWithTheFiles() async throws {
            let rig = try makeRig("choices-language")
            defer { try? FileManager.default.removeItem(at: rig.folder) }
            rig.model.selectedLanguage = "en"
            rig.model.pauseBatchQueue()
            let chosen = try CloudRuns.makeWAV("Lecture", in: rig.folder)
            let plain = try CloudRuns.makeWAV("Plain", in: rig.folder)

            let reply = await startBatch(rig, [chosen], ["language": .string("it"), "model": .string(Self.whisperBase)])
            rig.model.importBatchFiles([plain])
            await rig.model.awaitBatchImport()

            #expect(reply.ok)
            #expect(rig.model.selectedLanguage == "en")
            let jobs = rig.model.batchJobs
            try #require(jobs.count == 2)
            #expect(rig.model.batchJobChoices[jobs[0].id]?.language == "it")
            #expect(jobs[0].model == Self.whisperBase)
            #expect(rig.model.batchJobChoices[jobs[1].id] == nil)
            let fields = await jobFields(rig)
            #expect(fields.map { $0["language"] } == [.string("it"), .null])
            let chosenInput = try await rig.model.batchJobInput(for: jobs[0], options: rig.model.currentOptions)
            let plainInput = try await rig.model.batchJobInput(for: jobs[1], options: rig.model.currentOptions)
            #expect(chosenInput.options.language == "it")
            #expect(chosenInput.options.model == Self.whisperBase)
            #expect(plainInput.options.language == "en")

            let auto = try CloudRuns.makeWAV("Auto", in: rig.folder)
            #expect(await startBatch(rig, [auto], ["language": .string("auto")]).ok)
            let autoJob = try #require(rig.model.batchJobs.last)
            let autoInput = try await rig.model.batchJobInput(for: autoJob, options: rig.model.currentOptions)
            #expect(autoInput.options.language == nil)
            #expect(rig.model.selectedLanguage == "en")
            rig.model.clearBatch()
        }

        @Test("an unknown model, format or language queues nothing and names what is allowed")
        func unknownValuesQueueNothing() async throws {
            let rig = try makeRig("choices-unknown")
            defer { try? FileManager.default.removeItem(at: rig.folder) }
            rig.model.pauseBatchQueue()
            let file = try CloudRuns.makeWAV("Unknown", in: rig.folder)

            let model = await startBatch(rig, [file], ["model": .string("openai_whisper-large-v9")])
            let format = await startBatch(rig, [file], ["exportFormats": .array([.string("txt"), .string("docz")])])
            let language = await startBatch(rig, [file], ["language": .string("xx")])
            let folder = await startBatch(rig, [file], ["exportDir": .string("relative/folder")])

            #expect(model.error?.code == "INVALID_ARGS")
            #expect(model.error?.message.contains(Self.whisperBase) == true)
            #expect(format.error?.code == "INVALID_ARGS")
            #expect(format.error?.message.contains("srt") == true)
            #expect(language.error?.code == "INVALID_ARGS")
            #expect(language.error?.message.contains("auto") == true)
            #expect(folder.error?.code == "INVALID_ARGS")
            await rig.model.awaitBatchImport()
            #expect(rig.model.batchJobs.isEmpty)
            #expect(rig.model.batchJobChoices.isEmpty)
        }

        @Test("a restored queue keeps each row's choices")
        func restoredQueueKeepsChoices() async throws {
            let rig = try makeRig("choices-restore")
            defer { try? FileManager.default.removeItem(at: rig.folder) }
            rig.model.pauseBatchQueue()
            let file = try CloudRuns.makeWAV("Restored", in: rig.folder)
            let exports = rig.folder.appendingPathComponent("out", isDirectory: true)
            let reply = await startBatch(rig, [file], [
                "language": .string("auto"), "model": .string(Self.whisperBase),
                "exportFormats": .array([.string("srt"), .string("txt")]), "exportDir": .string(exports.path),
            ])
            #expect(reply.ok)
            let queued = try #require(rig.model.batchJobs.first)
            let chosen = try #require(rig.model.batchJobChoices[queued.id])

            let relaunched = CloudRuns.makeModel("choices-restore-relaunch")
            try FileManager.default.createDirectory(
                at: relaunched.batchQueueFileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try FileManager.default.copyItem(at: rig.model.batchQueueFileURL, to: relaunched.batchQueueFileURL)
            relaunched.restoreBatchQueue()

            let restored = try #require(relaunched.batchJobs.first)
            #expect(restored.model == Self.whisperBase)
            #expect(relaunched.batchJobChoices[restored.id] == chosen)
            #expect(chosen == BatchJobChoices(language: "", exportFormats: [.srt, .txt], exportFolder: exports.standardizedFileURL))
            rig.model.clearBatch()
            relaunched.clearBatch()
        }

        @Test("a file queued with choices runs on this Mac even with a service picked for files, and exports where it was asked")
        func choicesKeepTheFileOnThisMac() async throws {
            try await withMocksCleared(.transcriber) {
                let engines = await CloudRuns.installEngines()
                let rig = try makeRig("choices-local")
                defer { try? FileManager.default.removeItem(at: rig.folder) }
                let chosen = try CloudRuns.makeWAV("Chosen", in: rig.folder)
                let plain = try CloudRuns.makeWAV("Plain", in: rig.folder)
                let exports = rig.folder.appendingPathComponent("exports", isDirectory: true)
                rig.model.pauseBatchQueue()
                rig.model.chooseFileTranscriptionService(CloudRuns.groq.id)

                let reply = await startBatch(rig, [chosen], [
                    "language": .string("it"), "exportFormats": .array([.string("txt")]), "exportDir": .string(exports.path),
                ])
                rig.model.importBatchFiles([plain])
                await rig.model.awaitBatchImport()

                #expect(reply.ok)
                let ids = rig.model.batchJobs.map(\.id)
                try #require(ids.count == 2)
                #expect(rig.model.batchJobServiceName(ids[0]) == nil)
                #expect(rig.model.batchJobServiceName(ids[1]) == "Groq")
                let input = try await rig.model.batchJobInput(for: rig.model.batchJobs[0], options: rig.model.currentOptions)
                #expect(input.options.cloud == nil)

                rig.model.resumeBatchQueue()
                let finished = await waitUntil(timeoutMs: 10_000) { rig.model.batchJobs.allSatisfy { $0.status == .done } }
                #expect(finished)
                #expect(await CloudRuns.sentTo(engines.online) == ["Groq"])
                #expect(await engines.onDevice.options.map(\.language) == ["it"])
                let written = await waitUntil(timeoutMs: 10_000) { rig.model.batchExports[ids[0]] != nil }
                #expect(written)
                let target = exports.appendingPathComponent("Chosen.txt")
                #expect(rig.model.batchExports[ids[0]]?.written.map(\.standardizedFileURL) == [target.standardizedFileURL])
                #expect(FileManager.default.fileExists(atPath: target.path))
                rig.model.clearBatch()
            }
        }
    }
}
