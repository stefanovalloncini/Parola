import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Takes waiting for a recording")
struct TakesAfterRecordingTests {

    @Test("a take stopped while it runs goes back to the head of the line, ahead of the takes stopped after it")
    func steppedBackTakeLeadsTheLine() {
        var line = TakesAfterRecording()
        line.add("first")
        line.add("second")
        #expect(line.startNext() == "first")
        line.add("third")

        line.stepBack()

        #expect(line.waiting == ["first", "second", "third"])
        #expect(line.state(of: "first") == .waiting)
        line.add("second")
        #expect(line.waiting == ["first", "second", "third"], "a take already waiting keeps its place")
        line.remove("second")
        #expect(line.startNext() == "first")
        #expect(line.state(of: "first") == .transcribing)
        line.remove("first")
        #expect(line.running == nil)
        #expect(line.waiting == ["third"])
    }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Takes transcribed after a recording", .serialized)
    struct TakesAfterRecordingFlowTests {
        private static let words = "the earlier take's words"

        private func installWords(gate: MockTranscriberGate? = nil, log: MockTranscriberLog? = nil) async {
            await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(
                segments: [TranscriptSegmentSeed(start: 0, end: 1, text: Self.words)], gate: gate, log: log
            ))
        }

        private func makeModel(_ label: String) async -> AppModel {
            let model = makeRecordingModel(label)
            model.settings.useStreaming = false
            await model.pinModel("openai_whisper-tiny")
            return model
        }

        /// A take saved without words, as a recording's start leaves the one it stopped.
        private func untranscribedTake(_ model: AppModel, _ label: String) async throws -> LibraryEntry {
            let wav = try makeTakeWAV("after-recording-\(label)")
            defer { try? FileManager.default.removeItem(at: wav) }
            return try await model.saveTake(
                AppModel.untranscribedTranscript(of: wav, language: nil), audio: wav, title: "\(label) take (not transcribed)",
                source: .microphone, category: .transcription, landingAs: .salvagedTake, recovery: nil
            ).value
        }

        private func text(of id: LibraryEntry.ID, in model: AppModel) async -> String {
            (try? await model.library.load(id).document.transcript.text) ?? ""
        }

        private func title(of id: LibraryEntry.ID, in model: AppModel) async -> String? {
            try? await model.library.load(id).entry.title
        }

        private func audio(of id: LibraryEntry.ID, in model: AppModel) async throws -> URL? {
            try await model.library.load(id).document.audioURL
        }

        @Test("a take a new recording stopped is saved at once, waits while that recording runs, and is transcribed once it stops")
        func stoppedTakeIsTranscribedAfterTheRecording() async throws {
            try await withMocksCleared([.transcriber, .audioSource]) {
                let gate = MockTranscriberGate()
                await installWords(gate: gate)
                let model = await makeModel("after-recording")
                try await startFixtureTake(model)
                model.stopRecordingAndTranscribe()
                await waitUntil { ContentRoutes.stageTranscription(for: model) != nil }

                try await startFixtureTake(model)

                let earlier = try #require(await landedEntry(model))
                #expect(earlier.title.hasSuffix("(not transcribed)"))
                let waits = await waitUntil { model.takesAfterRecording.state(of: earlier.id) == .waiting }
                #expect(waits)
                await gate.open()
                await settle()
                #expect(model.takesAfterRecording.state(of: earlier.id) == .waiting, "nothing runs while the new take records")
                #expect(await text(of: earlier.id, in: model).isEmpty)

                model.stopRecordingAndTranscribe()

                let landed = await waitUntil { await text(of: earlier.id, in: model) == Self.words }
                #expect(landed)
                let renamed = await waitUntil { await title(of: earlier.id, in: model)?.hasSuffix("(not transcribed)") == false }
                #expect(renamed, "its title loses the note, as Transcribe takes it off")
                #expect(model.takesAfterRecording.isEmpty)
                await waitUntil { !model.hasPendingTakeWork }
            }
        }

        @Test("takes waiting for a recording are transcribed one at a time, in the order they were stopped")
        func waitingTakesRunInOrder() async throws {
            let wav = try makeTakeWAV("after-recording-order-take")
            defer { try? FileManager.default.removeItem(at: wav) }
            try await withMocksCleared(.transcriber) {
                let log = MockTranscriberLog()
                await installWords(log: log)
                let model = await makeModel("after-recording-order")
                let first = try await untranscribedTake(model, "first")
                let second = try await untranscribedTake(model, "second")
                model.installTestTake(source: .microphone, liveSource: StubSource(url: wav))

                model.transcribeAfterRecording(first)
                model.transcribeAfterRecording(second)
                await settle()
                #expect(await log.urls.isEmpty, "nothing runs while a take records")
                #expect(model.takesAfterRecording.waiting == [first.id, second.id])

                model.endTestTake()

                let both = await waitUntil { await text(of: second.id, in: model) == Self.words }
                #expect(both)
                #expect(await text(of: first.id, in: model) == Self.words)
                let order = try [await audio(of: first.id, in: model), await audio(of: second.id, in: model)].compactMap(\.self)
                let ran = await log.urls
                #expect(ran.map(\.standardizedFileURL) == order.map(\.standardizedFileURL))
            }
        }

        @Test("a waiting take does not start while a meeting records, Live Captions run or a call is on")
        func waitsForMeetingsCaptionsAndCalls() async throws {
            let wav = try makeTakeWAV("after-recording-meeting")
            defer { try? FileManager.default.removeItem(at: wav) }
            try await withMocksCleared(.transcriber) {
                let log = MockTranscriberLog()
                await installWords(log: log)
                let model = await makeModel("after-recording-blockers")
                let calls = CallYield()
                model.callYield = calls
                let captions = LiveCaptionsController(showsPanel: false)
                model.liveCaptions = captions
                let take = try await untranscribedTake(model, "blocked")
                model.pendingRecordingCategory = .meeting
                model.installTestTake(source: .systemAudio, liveSource: StubSource(url: wav), callApp: "Acme Conference")
                model.transcribeAfterRecording(take)

                captions.state.isActive = true
                model.endTestTake()
                await settle()
                #expect(await log.urls.isEmpty, "Live Captions hold it once the meeting ends")

                calls.setCallActive(true)
                captions.state.isActive = false
                await settle()
                #expect(await log.urls.isEmpty, "a call holds it once the captions stop")
                #expect(model.takesAfterRecording.state(of: take.id) == .waiting)

                calls.setCallActive(false)
                model.callYieldChanged()

                let landed = await waitUntil { await text(of: take.id, in: model) == Self.words }
                #expect(landed)
                withExtendedLifetime(captions) {}
            }
        }

        @Test("Transcribe pressed on a waiting take runs it once, and it waits no more")
        func transcribeMeanwhileRunsOnce() async throws {
            try await withMocksCleared(.transcriber) {
                let log = MockTranscriberLog()
                await installWords(log: log)
                let model = await makeModel("after-recording-manual")
                let captions = LiveCaptionsController(showsPanel: false)
                model.liveCaptions = captions
                captions.state.isActive = true
                let take = try await untranscribedTake(model, "manual")
                model.transcribeAfterRecording(take)
                _ = try await model.openEntry(take.id)

                model.transcribeLoadedEntry()

                #expect(model.takesAfterRecording.isEmpty)
                let landed = await waitUntil { await text(of: take.id, in: model) == Self.words }
                #expect(landed)
                captions.state.isActive = false
                await settle()
                #expect(await log.urls.count == 1, "the take ran once")
                withExtendedLifetime(captions) {}
            }
        }

        @Test("a waiting take moved to Recently Deleted is dropped without a word")
        func deletedWhileWaitingIsDropped() async throws {
            let wav = try makeTakeWAV("after-recording-deleted-take")
            defer { try? FileManager.default.removeItem(at: wav) }
            try await withMocksCleared(.transcriber) {
                let log = MockTranscriberLog()
                await installWords(log: log)
                let model = await makeModel("after-recording-deleted")
                let take = try await untranscribedTake(model, "deleted")
                model.installTestTake(source: .microphone, liveSource: StubSource(url: wav))
                model.transcribeAfterRecording(take)
                model.dismissExportNotice()

                model.deleteEntry(take.id)

                let gone = await waitUntil { await model.library.list().isEmpty }
                #expect(gone)
                #expect(model.takesAfterRecording.isEmpty)
                model.endTestTake()
                await settle()
                #expect(await log.urls.isEmpty)
                #expect(model.exportNotice?.tone != .failure)
                #expect(model.nonFatalWarning == nil)
            }
        }

        @Test("a waiting take a third recording stops while it runs waits again with its audio, and still lands")
        func thirdRecordingStopsItAgain() async throws {
            try await withMocksCleared([.transcriber, .audioSource]) {
                let gate = MockTranscriberGate()
                let log = MockTranscriberLog()
                await installWords(gate: gate, log: log)
                let model = await makeModel("after-recording-third")
                let take = try await untranscribedTake(model, "third")
                model.transcribeAfterRecording(take)
                let running = await waitUntil { model.takesAfterRecording.state(of: take.id) == .transcribing }
                #expect(running)
                await waitUntil { await log.urls.count == 1 }

                try await startFixtureTake(model)

                #expect(model.takesAfterRecording.state(of: take.id) == .waiting)
                let kept = try #require(try await audio(of: take.id, in: model))
                #expect(FileManager.default.fileExists(atPath: kept.path))
                await gate.open()
                await settle()
                #expect(await log.urls.count == 1, "it waits while the take records")

                model.stopRecordingAndTranscribe()

                let landed = await waitUntil { await text(of: take.id, in: model) == Self.words }
                #expect(landed)
                #expect(model.takesAfterRecording.isEmpty)
                await waitUntil { !model.hasPendingTakeWork }
            }
        }
    }
}
