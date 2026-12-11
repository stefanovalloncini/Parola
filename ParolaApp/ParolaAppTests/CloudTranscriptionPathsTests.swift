import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// A Mac whose online service and on-device model both answer from mocks, each keeping a log: no run here reaches the network.
@MainActor
enum CloudRuns {
    static let appleSpeech = "apple-speech-analyzer"
    static let services = [
        AIServiceConfig(kind: .openAI, name: "Work OpenAI", model: "gpt-4o-mini"),
        AIServiceConfig(kind: .groq, name: "Groq", model: "openai/gpt-oss-120b"),
    ]
    static var workOpenAI: AIServiceConfig { services[0] }
    static var groq: AIServiceConfig { services[1] }

    static func makeModel(_ label: String, defaults: UserDefaults = temporaryDefaults(), managed: [String: Any]? = nil) -> AppModel {
        if let managed { defaults.set(managed, forKey: "com.apple.configuration.managed") }
        let model = AppModel(
            skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("cloud-runs-\(label)"),
            features: Set(ParolaFeature.allCases)
        )
        model.settings.selectedModel = appleSpeech
        model.cardMetadataOperation = { _ in nil }
        model.completionSoundPlayer = {}
        model.settings.playSoundWhenFinished = false
        model.setAIServices(services)
        return model
    }

    static func installEngines(
        online: MockTranscriberLog = MockTranscriberLog(), onDevice: MockTranscriberLog = MockTranscriberLog()
    ) async -> (online: MockTranscriberLog, onDevice: MockTranscriberLog) {
        await MockTranscriberRegistry.shared.install(engineID: .cloud, response: MockTranscriberResponse(
            segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "from the service")], log: online
        ))
        await MockTranscriberRegistry.shared.install(engineID: .appleSpeech, response: MockTranscriberResponse(
            segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "on this Mac")], log: onDevice
        ))
        return (online, onDevice)
    }

    static func sentTo(_ log: MockTranscriberLog) async -> [String?] {
        await log.options.map { $0.cloud?.service.name }
    }

    static func folder(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-cloud-runs-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func makeWAV(_ name: String, in folder: URL) throws -> URL {
        let sampleRate = 16_000, channels = 1, bytesPerSample = 2
        let frames = Int(Double(sampleRate) * 0.3)
        let dataBytes = frames * channels * bytesPerSample
        var data = Data()
        func ascii(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
        func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        ascii("RIFF"); le32(UInt32(36 + dataBytes)); ascii("WAVE")
        ascii("fmt "); le32(16); le16(1); le16(UInt16(channels))
        le32(UInt32(sampleRate)); le32(UInt32(sampleRate * channels * bytesPerSample))
        le16(UInt16(channels * bytesPerSample)); le16(UInt16(bytesPerSample * 8))
        ascii("data"); le32(UInt32(dataBytes))
        var samples = Data(count: dataBytes)
        // The name in the samples gives each file its own digest, so the library's duplicate check skips none of them.
        samples.replaceSubrange(0..<min(name.utf8.count, dataBytes), with: Array(name.utf8).prefix(dataBytes))
        data.append(samples)
        let url = folder.appendingPathComponent("\(name).wav")
        try data.write(to: url)
        return url
    }

    static func fallbackLabel(_ model: AppModel) -> String {
        AppModel.modelLabel(model.settings.selectedModel)
    }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Online transcription in the queue", .serialized)
    struct CloudQueueTests {

        @Test("files queued while a service is picked go to it, keep it in the queue file and say so on the bridge, and files queued on this Mac never go")
        func queuedFilesFollowTheFileChoice() async throws {
            try await withMocksCleared(.transcriber) {
                let engines = await CloudRuns.installEngines()
                let model = CloudRuns.makeModel("queue")
                let folder = try CloudRuns.folder("queue")
                defer { try? FileManager.default.removeItem(at: folder) }
                let online = try CloudRuns.makeWAV("Online", in: folder)
                let local = try CloudRuns.makeWAV("Local", in: folder)
                model.pauseBatchQueue()

                model.chooseFileTranscriptionService(CloudRuns.groq.id)
                model.importBatchFiles([online])
                await model.awaitBatchImport()
                model.chooseFileTranscriptionService(nil)
                model.importBatchFiles([local])
                await model.awaitBatchImport()

                let ids = model.batchJobs.map(\.id)
                try #require(ids.count == 2)
                #expect(model.batchJobServiceName(ids[0]) == "Groq")
                #expect(model.batchJobServiceName(ids[1]) == nil)
                let rows = model.batchJobs.map { ParolaAutomationServer.batchJobValue($0, in: model) }
                guard case .object(let onlineRow) = rows[0], case .object(let localRow) = rows[1] else {
                    Issue.record("expected two row objects")
                    return
                }
                #expect(onlineRow["service"] == .string("Groq"))
                #expect(onlineRow["online"] == .bool(true))
                #expect(localRow["service"] == .null)
                #expect(localRow["online"] == .bool(false))
                let saved = try JSONDecoder().decode([SavedQueueJob].self, from: Data(contentsOf: model.batchQueueFileURL))
                #expect(saved.map(\.service) == [CloudRuns.groq.id, nil])

                model.resumeBatchQueue()
                let finished = await waitUntil(timeoutMs: 10_000) { model.batchJobs.allSatisfy { $0.status == .done } }
                #expect(finished)
                let sent = await CloudRuns.sentTo(engines.online)
                #expect(sent == ["Groq"])
                let onDevice = await engines.onDevice.urls.count
                #expect(onDevice == 1)
                model.clearBatch()
            }
        }

        @Test("a server of your own with a transcription model takes queued files, and its row says the audio stays on this Mac")
        func customEndpointTakesQueuedFiles() async throws {
            try await withMocksCleared(.transcriber) {
                let engines = await CloudRuns.installEngines()
                let model = CloudRuns.makeModel("queue-custom")
                let home = AIServiceConfig(
                    kind: .custom, name: "Home Whisper", endpoint: URL(string: "http://localhost:8000/v1")!, model: "chat",
                    transcriptionModel: "whisper-large-v3"
                )
                model.addAIService(home)
                let folder = try CloudRuns.folder("queue-custom")
                defer { try? FileManager.default.removeItem(at: folder) }
                let file = try CloudRuns.makeWAV("Home", in: folder)
                model.pauseBatchQueue()

                model.chooseFileTranscriptionService(home.id)
                model.importBatchFiles([file])
                await model.awaitBatchImport()

                let id = try #require(model.batchJobs.first?.id)
                #expect(model.batchJobServiceName(id) == "Home Whisper")
                #expect(model.batchJobServiceHelp(id) == "Home Whisper · the audio stays on this Mac")
                model.resumeBatchQueue()
                let finished = await waitUntil(timeoutMs: 10_000) { model.batchJobs.allSatisfy { $0.status == .done } }
                #expect(finished)
                let options = await engines.online.options
                let targets = options.compactMap { $0.cloud?.service }
                #expect(targets.map(\.model) == ["whisper-large-v3"])
                #expect(targets.map(\.baseURL.absoluteString) == ["http://localhost:8000/v1"])
                model.clearBatch()
            }
        }

        @Test("a restored row keeps its service, and one whose service is gone runs on this Mac with the reason shown")
        func restoredRowsKeepOrLoseTheirService() async throws {
            try await withMocksCleared(.transcriber) {
                let engines = await CloudRuns.installEngines()
                let model = CloudRuns.makeModel("queue-restore")
                let folder = try CloudRuns.folder("queue-restore")
                defer { try? FileManager.default.removeItem(at: folder) }
                let kept = try CloudRuns.makeWAV("Kept", in: folder)
                let orphan = try CloudRuns.makeWAV("Orphan", in: folder)
                try FileManager.default.createDirectory(
                    at: model.batchQueueFileURL.deletingLastPathComponent(), withIntermediateDirectories: true
                )
                let rows = [SavedQueueJob(url: kept, service: CloudRuns.groq.id), SavedQueueJob(url: orphan, service: UUID())]
                try JSONEncoder().encode(rows).write(to: model.batchQueueFileURL)

                model.restoreBatchQueue()

                let ids = model.batchJobs.map(\.id)
                try #require(ids.count == 2)
                #expect(model.batchJobServiceName(ids[0]) == "Groq")
                #expect(model.batchJobServiceName(ids[1]) == nil)
                let label = CloudRuns.fallbackLabel(model)
                #expect(model.batchCloudFallbackNotice == "The service picked for files is gone from AI Services, so files are transcribed on this Mac with \(label).")

                model.resumePendingBatchJobs()
                let finished = await waitUntil(timeoutMs: 10_000) { model.batchJobs.allSatisfy { $0.status == .done } }
                #expect(finished)
                let sent = await CloudRuns.sentTo(engines.online)
                #expect(sent == ["Groq"])
                let onDevice = await engines.onDevice.urls.count
                #expect(onDevice == 1)
                #expect(model.batchCloudFallbackNotice == nil)
                model.clearBatch()
            }
        }

        @Test("Keep AI on this Mac and the managed policy keep queued rows on this Mac, with the line saying why")
        func privacyAndPolicyKeepRowsHere() async throws {
            let folder = try CloudRuns.folder("queue-private")
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = try CloudRuns.makeWAV("Private", in: folder)

            let model = CloudRuns.makeModel("queue-private")
            model.pauseBatchQueue()
            model.chooseFileTranscriptionService(CloudRuns.groq.id)
            model.importBatchFiles([file])
            await model.awaitBatchImport()
            let job = try #require(model.batchJobs.first)
            model.settings.userPrivacyMode = true

            #expect(model.batchJobServiceName(job.id) == nil)
            let label = CloudRuns.fallbackLabel(model)
            #expect(model.batchCloudFallbackNotice == "AI stays on this Mac, so files are transcribed here with \(label).")
            let input = try await model.batchJobInput(for: job, options: model.currentOptions)
            #expect(input.options.cloud == nil)
            model.clearBatch()

            let managed = CloudRuns.makeModel("queue-policy", managed: ["disableCloudTranscription": true])
            managed.pauseBatchQueue()
            try FileManager.default.createDirectory(
                at: managed.batchQueueFileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try JSONEncoder().encode([SavedQueueJob(url: file, service: CloudRuns.groq.id)]).write(to: managed.batchQueueFileURL)
            managed.restoreBatchQueue()
            let restored = try #require(managed.batchJobs.first)

            #expect(managed.batchJobServiceName(restored.id) == nil)
            let managedLabel = CloudRuns.fallbackLabel(managed)
            #expect(managed.batchCloudFallbackNotice == "Your organization doesn't allow sending audio to an online service, so files are transcribed on this Mac with \(managedLabel).")
            let managedInput = try await managed.batchJobInput(for: restored, options: managed.currentOptions)
            #expect(managedInput.options.cloud == nil)
            managed.clearBatch()
        }

        @Test("a service failure fails its row in the service's words, the rest wait as before, and Retry keeps the service")
        func failureFailsTheRowAlone() async throws {
            let model = CloudRuns.makeModel("queue-failure")
            model.pauseBatchQueue()
            let failing = BatchJob(url: URL(fileURLWithPath: "/tmp/CloudQueueTests/Failing.wav"))
            let next = BatchJob(url: URL(fileURLWithPath: "/tmp/CloudQueueTests/Next.wav"))
            model.batchJobServices[failing.id] = CloudRuns.groq.id
            model.batchJobs = [failing, next]

            await model.handleBatchEvent(.started(jobID: failing.id))
            await model.handleBatchEvent(.failed(jobID: failing.id, reason: "refused", error: CloudTranscriptionError.refusedKey(service: "Groq")))

            #expect(model.batchJobs.map(\.status) == [.failed, .pending])
            #expect(model.batchJobs.first?.error == "Groq refused the API key.")
            #expect(model.heldBatchJobIDs.isEmpty)
            model.retryBatchJob(failing.id)
            #expect(model.batchJobs.first?.status == .pending)
            #expect(model.batchJobServiceName(failing.id) == "Groq")
            model.clearBatch()
        }

        @Test("picking a model on this Mac for a row takes it off its service")
        func rowModelPickClearsTheService() {
            let model = CloudRuns.makeModel("queue-row-model")
            model.pauseBatchQueue()
            let job = BatchJob(url: URL(fileURLWithPath: "/tmp/CloudQueueTests/Row.wav"))
            model.batchJobServices[job.id] = CloudRuns.groq.id
            model.batchJobs = [job]

            model.setBatchJobsModel([job.id], to: nil)

            #expect(model.batchJobServiceName(job.id) == nil)
            model.clearBatch()
        }
    }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Online transcription for Transcribe Again", .serialized)
    struct CloudRerunTests {

        private func seed(
            _ model: AppModel, in folder: URL, madeBy modelName: String = CloudRuns.appleSpeech, source: EntrySource = .file
        ) async throws -> LibraryEntry {
            let audio = try CloudRuns.makeWAV("Board", in: folder)
            let entry = try await model.library.add(
                transcript: Transcript(
                    segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "the old take")], language: "en", modelName: modelName
                ),
                audioSource: audio, category: .transcription, title: "Board meeting", source: source
            )
            model.refreshLibrary()
            await waitUntil(timeoutMs: 10_000) { model.libraryEntry(id: entry.id) != nil }
            model.loadEntry(entry.id)
            await waitUntil(timeoutMs: 10_000) { model.selectedEntryID == entry.id && model.transcript != nil }
            return entry
        }

        private func confirmAndWait(_ model: AppModel) async {
            model.confirmTranscribeAgain()
            await waitUntil(timeoutMs: 10_000) { model.retranscribeRequest == nil && model.phase == .ready }
        }

        @Test("a service picked in the Model menu gets the audio and says so first; a model on this Mac keeps it here")
        func pickedServiceReachesIt() async throws {
            try await withMocksCleared(.transcriber) {
                let engines = await CloudRuns.installEngines()
                let model = CloudRuns.makeModel("rerun-pick")
                let folder = try CloudRuns.folder("rerun-pick")
                defer { try? FileManager.default.removeItem(at: folder) }
                _ = try await seed(model, in: folder)

                #expect(model.transcribeAgainServices.map(\.name) == ["Work OpenAI", "Groq"])
                #expect(model.transcribeAgainTitle == "Transcribe Again")
                model.askToTranscribeAgain(service: CloudRuns.groq.id)
                let ask = try #require(model.pendingRetranscribe)
                #expect(ask.service?.name == "Groq")
                #expect(ContentSheetsModifier.retranscribeMessage(for: ask).hasSuffix("The audio leaves this Mac and goes to Groq."))
                await confirmAndWait(model)

                #expect(model.transcript?.segments.first?.text == "from the service")
                let sent = await CloudRuns.sentTo(engines.online)
                #expect(sent == ["Groq"])
                let stayed = await engines.onDevice.urls.count
                #expect(stayed == 0)

                model.askToTranscribeAgain(model: CloudRuns.appleSpeech, label: "Apple Speech")
                #expect(model.pendingRetranscribe?.service == nil)
                await confirmAndWait(model)

                #expect(model.transcript?.segments.first?.text == "on this Mac")
                let sentAfter = await CloudRuns.sentTo(engines.online)
                #expect(sentAfter == ["Groq"])
            }
        }

        @Test("the bridge's re-run sends to a service Transcribe Again offers for the entry, and names no other")
        func bridgeRerunThroughAService() async throws {
            try await withMocksCleared(.transcriber) {
                let engines = await CloudRuns.installEngines()
                let model = AppModel(bootstrap: AppBootstrap(
                    mode: .test, library: makeTempLibraryURL("cloud-runs-rerun-bridge"), defaultsOverride: temporaryDefaults(),
                    sideEffects: [], filePicker: TestFilePicker(), enabledFeaturesOverride: Set(ParolaFeature.allCases)
                ))
                model.settings.selectedModel = CloudRuns.appleSpeech
                model.cardMetadataOperation = { _ in nil }
                model.completionSoundPlayer = {}
                model.settings.playSoundWhenFinished = false
                model.setAIServices(CloudRuns.services)
                let folder = try CloudRuns.folder("rerun-bridge")
                defer { try? FileManager.default.removeItem(at: folder) }
                let entry = try await seed(model, in: folder)
                let server = try ParolaAutomationServer(model: model)
                let context = AutomationContext(model: model, server: server)
                let found = server.libraryCommands().first { $0.name == "retranscribeEntry" }
                let command = try #require(found)

                var refused: AutomationError?
                do {
                    _ = try await command.handler(try command.validate(AutomationArgs([
                        "entryID": .string(entry.id), "service": .string(UUID().uuidString),
                    ])), context)
                } catch let error as AutomationError {
                    refused = error
                }
                guard case .invalidArgs(let field, _)? = refused else { Issue.record("expected INVALID_ARGS, got \(String(describing: refused))"); return }
                #expect(field == "service")

                _ = try await command.handler(try command.validate(AutomationArgs([
                    "entryID": .string(entry.id), "service": .string(CloudRuns.groq.id.uuidString),
                ])), context)
                await waitUntil(timeoutMs: 10_000) { model.retranscribeRequest == nil && model.phase == .ready }

                let sent = await CloudRuns.sentTo(engines.online)
                #expect(sent == ["Groq"])
                #expect(model.transcript?.segments.first?.text == "from the service")
                withExtendedLifetime(server) {}
            }
        }

        @Test("plain Transcribe Again goes back to the service a transcript came from, named before it runs, while it may")
        func plainRerunFollowsTheLastService() async throws {
            try await withMocksCleared(.transcriber) {
                let engines = await CloudRuns.installEngines()
                let model = CloudRuns.makeModel("rerun-plain")
                let folder = try CloudRuns.folder("rerun-plain")
                defer { try? FileManager.default.removeItem(at: folder) }
                _ = try await seed(model, in: folder, madeBy: "Groq · whisper-large-v3")

                model.settings.userPrivacyMode = true
                #expect(model.transcribeAgainServices.isEmpty)
                #expect(model.transcribeAgainTitle == "Transcribe Again")
                model.askToTranscribeAgain()
                #expect(model.pendingRetranscribe?.service == nil)
                model.pendingRetranscribe = nil
                model.retranscribeCurrentEntry(model: CloudRuns.appleSpeech, language: nil, service: CloudRuns.groq.id)
                #expect(model.retranscribeRequest == nil)

                model.settings.userPrivacyMode = false
                #expect(model.transcribeAgainTitle == "Transcribe Again with Groq")
                model.askToTranscribeAgain()
                let ask = try #require(model.pendingRetranscribe)
                #expect(ask.service?.id == CloudRuns.groq.id)
                #expect(ask.choiceLabel == "Groq")
                await confirmAndWait(model)

                let sent = await CloudRuns.sentTo(engines.online)
                #expect(sent == ["Groq"])
                let stayed = await engines.onDevice.urls.count
                #expect(stayed == 0)
            }
        }

        @Test("a recording's transcript, and any transcript under the managed policy, is offered no service")
        func recordingsAndPolicyOfferNone() async throws {
            let folder = try CloudRuns.folder("rerun-none")
            defer { try? FileManager.default.removeItem(at: folder) }

            let model = CloudRuns.makeModel("rerun-recording")
            _ = try await seed(model, in: folder, madeBy: "Groq · whisper-large-v3", source: .microphone)
            #expect(model.transcribeAgainServices.isEmpty)
            #expect(model.transcribeAgainService == nil)

            let managed = CloudRuns.makeModel("rerun-policy", managed: ["disableCloudTranscription": true])
            _ = try await seed(managed, in: folder, madeBy: "Groq · whisper-large-v3")
            #expect(managed.transcribeAgainServices.isEmpty)
            #expect(managed.transcribeAgainTitle == "Transcribe Again")
        }
    }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Online transcription for watched folders", .serialized)
    struct CloudWatchedFolderTests {

        private struct Lane {
            let model: AppModel
            let root: URL
            let folderIDs: [UUID]
            let files: [[URL]]
        }

        /// Each folder's files are written before the watch starts, and the start sweeps nothing, so only `handleWatchedArrival` brings them in.
        private func withLane(
            _ label: String, folders options: [WatchedFolderOptions], files names: [[String]], managed: [String: Any]? = nil,
            _ body: (Lane) async throws -> Void
        ) async throws {
            let root = try CloudRuns.folder("lane-\(label)")
            var watched: [WatchedFolder] = []
            var files: [[URL]] = []
            for (index, option) in options.enumerated() {
                let folder = root.appendingPathComponent("Inbox\(index)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                files.append(try names[index].map { try CloudRuns.makeWAV($0, in: folder) })
                let bookmark = try folder.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
                watched.append(WatchedFolder(bookmark: bookmark, displayPath: folder.path, options: option))
            }
            let defaults = temporaryDefaults()
            defaults.set(try JSONEncoder().encode(watched), forKey: "watchedFolders")
            let model = CloudRuns.makeModel("lane-\(label)", defaults: defaults, managed: managed)
            model.sweptFolders = { [] }
            _ = model.watchedFolders
            for folder in watched {
                await waitUntil { model.watchedFolders.watcher(for: folder.id) != nil }
            }
            let lane = Lane(model: model, root: root, folderIDs: watched.map(\.id), files: files)
            do {
                try await body(lane)
            } catch {
                await finish(lane)
                throw error
            }
            await finish(lane)
        }

        private func finish(_ lane: Lane) async {
            await lane.model.watchedFolders.stopWatching()
            try? FileManager.default.removeItem(at: lane.root)
        }

        private func landed(_ model: AppModel) async {
            await waitUntil(timeoutMs: 10_000) { model.watchedLaneIsIdle }
            await model.awaitLandingSteps()
        }

        private var toGroq: WatchedFolderOptions {
            var options = WatchedFolderOptions()
            options.transcriptionServiceID = CloudRuns.groq.id
            return options
        }

        @Test("a folder set to a service sends its files there; a folder on this Mac never follows the service picked for files")
        func theFolderDecides() async throws {
            try await withMocksCleared(.transcriber) {
                let engines = await CloudRuns.installEngines()
                try await withLane("choice", folders: [toGroq, WatchedFolderOptions()], files: [["Sent"], ["Kept"]]) { lane in
                    let model = lane.model
                    model.chooseFileTranscriptionService(CloudRuns.workOpenAI.id)

                    model.handleWatchedArrival(lane.files[0][0])
                    await landed(model)
                    model.handleWatchedArrival(lane.files[1][0])
                    await landed(model)

                    let sent = await CloudRuns.sentTo(engines.online)
                    #expect(sent == ["Groq"])
                    let stayed = await engines.onDevice.urls.count
                    #expect(stayed == 1)
                }
            }
        }

        @Test("a folder that waits in Batch hands its files over with its service")
        func heldFilesKeepTheService() async throws {
            try await withMocksCleared(.transcriber) {
                _ = await CloudRuns.installEngines()
                var options = toGroq
                options.autoTranscribes = false
                try await withLane("held", folders: [options], files: [["Waiting"]]) { lane in
                    let model = lane.model

                    model.handleWatchedArrival(lane.files[0][0])

                    let job = try #require(model.batchJobs.first)
                    #expect(model.batchJobServiceName(job.id) == "Groq")
                    model.clearBatch()
                }
            }
        }

        @Test("Keep AI on this Mac or the managed policy keep a folder set to a service on this Mac, and the row doesn't name it")
        func privacyAndPolicyKeepFilesHere() async throws {
            try await withMocksCleared(.transcriber) {
                let engines = await CloudRuns.installEngines()
                let folderOptions = toGroq
                try await withLane("private", folders: [folderOptions], files: [["Private"]]) { lane in
                    let model = lane.model
                    model.settings.userPrivacyMode = true

                    let label = CloudRuns.fallbackLabel(model)
                    #expect(model.cloudFallbackNotice(forService: CloudRuns.groq.id) == "AI stays on this Mac, so files are transcribed here with \(label).")
                    let shownName = model.transcriptionService(id: folderOptions.transcriptionServiceID)?.name
                    #expect(folderOptions.summary(presets: [], serviceName: shownName) == nil)
                    model.handleWatchedArrival(lane.files[0][0])
                    await landed(model)
                }
                try await withLane("policy", folders: [folderOptions], files: [["Managed"]], managed: ["disableCloudTranscription": true]) { lane in
                    lane.model.handleWatchedArrival(lane.files[0][0])
                    await landed(lane.model)
                }

                let sent = await CloudRuns.sentTo(engines.online)
                #expect(sent.isEmpty)
                let stayed = await engines.onDevice.urls.count
                #expect(stayed == 2)
            }
        }

        @Test("a service failure holds the line until Retry: a run that ends meanwhile doesn't send the file again")
        func failureWaitsForRetry() async throws {
            try await withMocksCleared(.transcriber) {
                _ = await CloudRuns.installEngines()
                let model = CloudRuns.makeModel("lane-failure")
                let arrival = WatchedArrival(url: URL(fileURLWithPath: "/tmp/CloudWatchedFolderTests/Held.wav"))
                model.watchedArrivals = [arrival]

                model.failArrival(arrival, error: CloudTranscriptionError.unreachable(service: "Groq", part: 1, of: 1), announces: true)

                #expect(model.watchedLanePausedAt != nil)
                #expect(model.watchedArrivals.map(\.id) == [arrival.id])
                #expect(model.arrivalNotice?.state == .paused("Groq couldn't be reached, so the file has no transcript."))
                model.foregroundClaimedSession()
                model.foregroundLetGo()
                await model.awaitArrivalDrain()
                #expect(model.watchedLanePausedAt != nil)
                model.retryArrivalNotice()
                #expect(model.watchedLanePausedAt == nil)
            }
        }

        /// A watched file whose run on `engine` fails, then Retry on its error pane, with a service picked for opened files.
        private func failThenRetry(
            _ label: String, folder: WatchedFolderOptions, failing engine: EngineID,
            engines: (online: MockTranscriberLog, onDevice: MockTranscriberLog)
        ) async throws {
            let boom = MockTranscriberResponse(failure: MockTranscriberFailure(code: .transcriptionFailed, message: "boom"))
            await MockTranscriberRegistry.shared.install(engineID: engine, response: boom)
            try await withLane(label, folders: [folder], files: [[label]]) { lane in
                let model = lane.model
                let file = lane.files[0][0]
                model.chooseFileTranscriptionService(CloudRuns.workOpenAI.id)
                model.handleWatchedArrival(file)
                let failed = await waitUntil(timeoutMs: 10_000) { model.canRetryFailedTranscription && model.watchedLaneIsIdle }
                #expect(failed)
                #expect(model.failedFileURL == file)

                _ = await CloudRuns.installEngines(online: engines.online, onDevice: engines.onDevice)
                await model.unloadTranscriptionSession()
                model.retryFailedTranscription()
                let landed = await waitUntil(timeoutMs: 10_000) { model.phase == .ready && model.transcript != nil }
                #expect(landed)
            }
        }

        @Test("Retry on a watched file's error pane runs where its folder says, never on the service picked for files")
        func errorPaneRetryKeepsTheFolderChoice() async throws {
            try await withMocksCleared(.transcriber) {
                let engines = await CloudRuns.installEngines()

                try await failThenRetry("OnThisMac", folder: WatchedFolderOptions(), failing: .appleSpeech, engines: engines)
                let sentFromThisMac = await CloudRuns.sentTo(engines.online)
                #expect(sentFromThisMac.isEmpty)
                let ranHere = await engines.onDevice.urls.count
                #expect(ranHere == 1)

                try await failThenRetry("ToGroq", folder: toGroq, failing: .cloud, engines: engines)
                let sentFromGroqFolder = await CloudRuns.sentTo(engines.online)
                #expect(sentFromGroqFolder == ["Groq"])
            }
        }

        @Test("a folder saved before this choice runs on this Mac, and a folder's summary names its service first")
        func oldFoldersStayAndSummaryNamesTheService() throws {
            let old = try JSONDecoder().decode(WatchedFolderOptions.self, from: Data(#"{"autoTranscribes":true}"#.utf8))
            #expect(old.transcriptionServiceID == nil)
            var options = toGroq
            options.includesSubfolders = false
            #expect(options.summary(presets: [], serviceName: "Groq") == "Audio sent to Groq · Only this folder")
        }
    }
}
