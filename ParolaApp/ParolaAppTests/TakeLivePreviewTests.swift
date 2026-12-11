import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

private let parakeet = "nvidia_parakeet-tdt-0.6b-v3"

/// A preview session the test drives: lines go in by `push`; its start can throw or hang until it is cancelled.
private actor ScriptedPreviewSession: StreamingTranscriber {
    private let stream: AsyncStream<StreamingEvent>
    private let events: AsyncStream<StreamingEvent>.Continuation
    private let startError: (any Error)?
    private let holdsStart: Bool
    private(set) var cancelled = false

    init(startError: (any Error)? = nil, holdsStart: Bool = false) {
        (stream, events) = AsyncStream.makeStream()
        self.startError = startError
        self.holdsStart = holdsStart
    }

    nonisolated func push(_ event: StreamingEvent) { events.yield(event) }

    func start(
        options: TranscriptionOptions, speakerLabeler: (any StreamingSpeakerLabeler)?, downloadProgress: (@Sendable (Double) -> Void)?
    ) async throws -> AsyncStream<StreamingEvent> {
        if let startError { throw startError }
        if holdsStart { try? await Task.sleep(for: .seconds(3600)) }
        return stream
    }

    func stop() async { events.finish() }

    func cancel() async {
        cancelled = true
        events.finish()
    }

    func currentModel() async -> String? { parakeet }
}

/// A capture that meters as it starts and keeps the tee it is handed.
private actor TeeCapture: LiveAudioSource {
    nonisolated let levelMeter = LevelMeter()
    let file: URL
    private(set) var teed = false

    init(file: URL) { self.file = file }

    func start() async throws { levelMeter.record(0.5) }
    func prepare() async throws -> URL { file }
    func cancel() async { try? FileManager.default.removeItem(at: file) }
    func inFlightURL() async -> URL? { file }
    func setTee(_ tee: (@Sendable ([Float]) -> Void)?) async { teed = tee != nil }
}

private struct PreviewDidNotStart: Error {}

@MainActor
@Suite("Mic take live preview")
struct TakeLivePreviewTests {
    @Test("a mic take previews on Parakeet in a language it speaks, with streaming on and a transcript wanted")
    func previewRule() async {
        let model = makeRecordingModel("preview-rule")
        await model.awaitModelListRefresh()
        model.settings.useStreaming = true
        model.settings.selectedModel = parakeet
        #expect(model.micTakePreviewModel(savesAudioOnly: false) == nil, "test mode has no Parakeet on this Mac")

        model.liveTranscriberOverride = { _ in ScriptedPreviewSession() }
        #expect(model.micTakePreviewModel(savesAudioOnly: false) == parakeet)
        #expect(model.micTakePreviewModel(savesAudioOnly: true) == nil)
        model.settings.selectedLanguage = "it"
        #expect(model.micTakePreviewModel(savesAudioOnly: false) == parakeet)
        model.settings.selectedLanguage = "ja"
        #expect(model.micTakePreviewModel(savesAudioOnly: false) == nil)
        model.settings.selectedLanguage = nil
        model.settings.useStreaming = false
        #expect(model.micTakePreviewModel(savesAudioOnly: false) == nil)
        model.settings.useStreaming = true
        await model.pinModel("openai_whisper-tiny")
        #expect(model.micTakePreviewModel(savesAudioOnly: false) == nil)
    }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Mic take live preview flow", .serialized)
    struct TakeLivePreviewFlowTests {
        private func line(_ id: Int, _ text: String) -> StreamingEvent {
            .confirmed(TranscriptSegment(id: id, start: Double(id), end: Double(id) + 0.9, text: " " + text))
        }

        /// A mic take on Parakeet whose preview session is `session`, once it captures and the session is made.
        private func startPreviewTake(_ model: AppModel, session: ScriptedPreviewSession) async throws -> TeeCapture {
            await model.awaitModelListRefresh()
            model.settings.selectedModel = parakeet
            model.settings.useStreaming = true
            model.liveTranscriberOverride = { _ in session }
            try FileManager.default.createDirectory(at: model.inflightRecordingsURL, withIntermediateDirectories: true)
            let file = try makeTakeWAV("preview", seconds: 1, in: model.inflightRecordingsURL, prefix: "parola-mic")
            let capture = TeeCapture(file: file)
            model.takeCaptureOverride = { _ in capture }
            model.startRecording(source: .microphone)
            let started = await waitUntil {
                model.recording?.state == .recording && model.liveSource != nil && model.liveMeeting?.session != nil
            }
            guard started else { throw PreviewDidNotStart() }
            return capture
        }

        private func storedTexts(_ model: AppModel, _ id: LibraryEntry.ID) async throws -> [String] {
            try await model.library.load(id).document.transcript.segments.map { $0.text.trimmingCharacters(in: .whitespaces) }
        }

        private func landsThroughTheFullPass(_ model: AppModel) async throws {
            let entry = try #require(await landedEntry(model))
            let written = await waitUntil { (try? await storedTexts(model, entry.id)) == ["full pass words"] }
            #expect(written)
            #expect(model.livePassStates[entry.id] == nil, "no live landing waits for a pass")
            #expect(model.liveMeeting == nil)
            let failed = if case .failed? = model.recording?.state { true } else { false }
            #expect(!failed)
        }

        @Test("a Parakeet mic take shows its words as it records, and only the full pass writes its transcript at Stop")
        func showsWordsThenLandsTheFullPass() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installMockTranscriber(segments: [(0, 1, "full pass words")], gate: gate)
                let model = makeRecordingModel("take-preview")
                let session = ScriptedPreviewSession()
                let capture = try await startPreviewTake(model, session: session)

                #expect(await capture.teed)
                #expect(model.recording?.livePreview == true)
                #expect(model.recording?.wordsShowLive == true)
                #expect(model.recording?.hasLiveText == false)
                session.push(line(0, "live words"))
                session.push(.partial(text: "still talking"))
                let shown = await waitUntil { model.liveSegments.count == 1 && model.livePartialText == "still talking" }
                #expect(shown)

                model.stopRecordingAndTranscribe()
                let transcribing = await waitUntil { model.recording?.isTranscribing == true }
                #expect(transcribing, "the take goes to its full pass, not to a live landing")
                #expect(model.livePassStates.isEmpty)
                #expect(model.liveSegments.isEmpty)
                let cancelled = await waitUntil { await session.cancelled }
                #expect(cancelled, "Stop cancels the preview rather than waiting for its last words")

                await gate.open()
                try await landsThroughTheFullPass(model)
            }
        }

        @Test("a preview that fails, at its start or later, leaves the take recording and its transcript to the full pass",
              arguments: [true, false])
        func failedPreviewKeepsTheTake(failsAtStart: Bool) async throws {
            try await withMocksCleared(.transcriber) {
                await installMockTranscriber(segments: [(0, 1, "full pass words")])
                let model = makeRecordingModel("take-preview-fails")
                let session = ScriptedPreviewSession(startError: failsAtStart ? ParolaError.engineLoadFailed("gone") : nil)
                _ = try await startPreviewTake(model, session: session)

                if !failsAtStart {
                    session.push(line(0, "live words"))
                    session.push(.failed("the decoder went away"))
                }
                let noted = await waitUntil { model.recording?.liveTextNote == .stopped }
                #expect(noted)
                #expect(model.recording?.livePreview == true, "the Stage keeps the layout it had, so nothing on it moves")
                await settle()
                #expect(model.recording?.state == .recording)
                #expect(model.takeIsRunning)

                model.stopRecordingAndTranscribe()
                try await landsThroughTheFullPass(model)
            }
        }

        @Test("a preview whose model never loads holds up neither the take nor its Stop")
        func stalledPreviewHoldsNothingUp() async throws {
            try await withMocksCleared(.transcriber) {
                await installMockTranscriber(segments: [(0, 1, "full pass words")])
                let model = makeRecordingModel("take-preview-stalls")
                let session = ScriptedPreviewSession(holdsStart: true)
                _ = try await startPreviewTake(model, session: session)
                #expect(model.recording?.liveTextNote == .loading)

                model.stopRecordingAndTranscribe()
                try await landsThroughTheFullPass(model)
                let cancelled = await waitUntil { await session.cancelled }
                #expect(cancelled)
            }
        }
    }
}
