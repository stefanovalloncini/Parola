import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

extension TranscriberMockSuites {
    @MainActor
    @Suite("Audio-only takes", .serialized)
    struct AudioOnlyTakeTests {
        private static let heard = [TranscriptSegmentSeed(start: 0, end: 1, text: "words from the model")]

        private func entries(_ model: AppModel, count: Int) async -> [LibraryEntry] {
            var listed: [LibraryEntry] = []
            await waitUntil { listed = await model.library.list(); return listed.count >= count }
            return listed
        }

        private func startTake(_ model: AppModel, audio: URL, wantsTranscript: Bool = false) async throws {
            model.takeCaptureOverride = { _ in DeletingCapture(file: audio) }
            model.startRecording(source: .microphone, wantsTranscript: wantsTranscript)
            let recording = await waitUntil { model.recording?.state == .recording }
            try #require(recording)
        }

        @Test("with Save the audio only, Stop keeps the audio without words, runs no model and opens the entry's page")
        func audioOnlyStop() async throws {
            let audio = try tempWAV("audio-only")
            defer { try? FileManager.default.removeItem(at: audio) }
            try await withMocksCleared([.transcriber, .streaming]) {
                let fileLog = MockTranscriberLog()
                let liveLog = MockTranscriberLog()
                await MockTranscriberRegistry.shared.install(
                    engineID: nil, response: MockTranscriberResponse(segments: Self.heard, log: fileLog)
                )
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(segments: Self.heard, log: liveLog))
                let model = makeRecordingModel("audio-only")
                model.settings.useStreaming = true
                await model.pinModel("openai_whisper-tiny")
                model.settings.recordingStopAction = .saveAudioOnly
                try await startTake(model, audio: audio)
                #expect(model.recording?.savesAudioOnly == true)
                #expect(model.recording?.isStreaming == false, "no live text runs")

                model.stopRecordingAndTranscribe()

                let saved = try #require(await entries(model, count: 1).first)
                #expect(saved.title.hasSuffix("(not transcribed)"))
                let stored = try await model.library.load(saved.id).document
                #expect(stored.transcript.segments.isEmpty)
                #expect(stored.transcript.modelName.isEmpty, "no model ran on it")
                #expect(stored.audioURL != nil)
                let opened = await waitUntil { model.selectedEntryID == saved.id && model.route == .transcript }
                #expect(opened)
                #expect(model.transcriptIsUntranscribed)
                #expect(await fileLog.urls.isEmpty)
                #expect(await liveLog.endings.isEmpty)
                #expect(model.phase != .transcribing(file: audio))
            }
        }

        @Test("with the default, Stop still transcribes the take")
        func defaultStillTranscribes() async throws {
            let audio = try tempWAV("default-stop")
            defer { try? FileManager.default.removeItem(at: audio) }
            try await withMocksCleared(.transcriber) {
                await MockTranscriberRegistry.shared.install(
                    engineID: nil, response: MockTranscriberResponse(segments: Self.heard)
                )
                let model = makeRecordingModel("default-stop")
                model.settings.useStreaming = false
                try await startTake(model, audio: audio)
                #expect(model.recording?.savesAudioOnly == false)

                model.stopRecordingAndTranscribe()

                let saved = try #require(await entries(model, count: 1).first)
                let stored = try await model.library.load(saved.id).document.transcript
                #expect(stored.text == "words from the model")
                #expect(!saved.title.hasSuffix("(not transcribed)"))
            }
        }

        @Test("a take a Shortcut starts, or stops, gets its transcript whatever the setting says")
        func intentsGetWords() async throws {
            let audio = try tempWAV("intent-start")
            let other = try tempWAV("intent-stop")
            defer { for file in [audio, other] { try? FileManager.default.removeItem(at: file) } }
            try await withMocksCleared(.transcriber) {
                await MockTranscriberRegistry.shared.install(
                    engineID: nil, response: MockTranscriberResponse(segments: Self.heard)
                )
                let started = makeRecordingModel("intent-start")
                started.settings.useStreaming = false
                started.settings.recordingStopAction = .saveAudioOnly
                try await startTake(started, audio: audio, wantsTranscript: true)
                #expect(started.recording?.savesAudioOnly == false)
                #expect(try await started.stopRecordingFromIntent() == "words from the model")

                let stopped = makeRecordingModel("intent-stop")
                stopped.settings.useStreaming = false
                stopped.settings.recordingStopAction = .saveAudioOnly
                try await startTake(stopped, audio: other)
                #expect(stopped.recording?.savesAudioOnly == true)
                #expect(try await stopped.stopRecordingFromIntent() == "words from the model")
            }
        }

        @Test("the first Transcribe on a take saved without words runs the model and language picked on its page and lands as a finished take")
        func firstTranscribeLandsFresh() async throws {
            let audio = try tempWAV("first-run")
            defer { try? FileManager.default.removeItem(at: audio) }
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await MockTranscriberRegistry.shared.install(
                    engineID: nil, response: MockTranscriberResponse(segments: Self.heard, gate: gate)
                )
                let model = makeRecordingModel("first-run")
                let recorder = MockDeliveryRecorder()
                model.delivery.setDestinations([.mock(MockDestination(
                    name: "Mock vault", autoSend: true, categories: Set(EntryCategory.allCases), recorder: recorder
                ))])
                let entry = try await model.library.add(
                    transcript: AppModel.untranscribedTranscript(of: audio, language: nil),
                    audioSource: audio,
                    title: "Recording 1 (not transcribed)"
                )
                await model.refreshLibraryAndWait()
                try await model.openEntry(entry.id)
                #expect(model.transcriptIsUntranscribed)
                #expect(model.firstTranscribeModel == model.settings.selectedModel)
                #expect(model.firstTranscribeLanguage == model.settings.selectedLanguage)

                model.pickFirstTranscribeModel("openai_whisper-base")
                model.pickFirstTranscribeLanguage("it")
                model.transcribeLoadedEntryWithPick()

                #expect(model.retranscribeRequest == RetranscribeRequest(
                    entryID: entry.id, modelName: "openai_whisper-base", language: "it"
                ))
                await gate.open()
                let landed = await waitUntil { model.transcript?.text == "words from the model" }
                #expect(landed)
                await model.awaitLandingSteps()
                #expect(await recorder.recorded().map(\.entryID) == [entry.id], "delivery runs, as it does for a take")
                #expect(model.libraryEntry(id: entry.id)?.title == "Recording 1")
                #expect(model.firstTranscribePick == nil)
            }
        }
    }
}
