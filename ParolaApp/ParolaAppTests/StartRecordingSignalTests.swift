import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// A capture whose file comes back once the test opens the gate, so its take stays finishing until then.
private struct HeldSource: LiveAudioSource {
    let url: URL
    let gate: FetchGate

    func start() async throws {}
    func prepare() async throws -> URL {
        await gate.wait()
        return url
    }
    func cancel() async {}
}

// Closures inside #expect/#require arguments can share a symbol with a later closure in the same test (Swift 6.4); bind waits first.
extension TranscriberMockSuites {
    @MainActor
    @Suite("Start Recording signal", .serialized)
    struct StartRecordingSignalTests {
        @Test("the Start Recording intent's signal starts a microphone take with no window open")
        func signalStartsATake() async throws {
            try await withMocksCleared(.audioSource) {
                let model = makeRecordingModel("start-signal")
                let folder = model.library.libraryURL.appendingPathComponent("fixtures", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let fixture = try makeTakeWAV("signal", in: folder, prefix: "parola-test")
                await MockAudioSourceRegistry.shared.install(kind: .mic, fixtureURL: fixture)
                model.settings.useStreaming = false
                let center = NotificationCenter()
                let token = AppDelegate.observeStartRecording(for: model, on: center)
                defer { center.removeObserver(token) }

                center.post(name: .parolaStartRecording, object: nil)

                let capturing = await waitUntil { model.recording?.state == .recording }
                let source = model.recording?.source
                let window = model.mainWindow
                #expect(capturing)
                #expect(source == .microphone)
                #expect(window == nil)
                await model.discardTake()
            }
        }

        @Test("another press of the shortcut, or Cancel, takes back the recording asked for while the last one finishes", .timeLimit(.minutes(1)), arguments: [false, true])
        func queuedStartIsTakenBack(byCancel: Bool) async throws {
            let audio = try makeTakeWAV("finishing-take-back")
            defer { try? FileManager.default.removeItem(at: audio) }
            try await withMocksCleared([.audioSource, .transcriber]) {
                let engine = MockTranscriberGate()
                await installMockTranscriber(segments: [(0, 1, "the last take")], gate: engine)
                let model = makeRecordingModel("start-taken-back")
                await model.pinModel("openai_whisper-tiny")
                model.settings.useStreaming = false
                let gate = FetchGate()
                model.installTestTake(source: .microphone, liveSource: HeldSource(url: audio, gate: gate))
                let last = model.recording?.takeID
                model.stopRecordingAndTranscribe()

                model.toggleMicRecording()
                let next = try #require(model.recording?.nextStart)
                if byCancel { model.cancelCurrentWork() } else { model.toggleMicRecording() }
                await gate.open()
                await next.value

                #expect(next.isCancelled)
                #expect(model.recording == nil || model.recording?.takeID == last)
                #expect(model.liveSource == nil)
                await engine.open()
                let ended = await waitUntil { !model.hasPendingTakeWork }
                #expect(ended, "the last take's run ends before its mock transcriber goes")
                model.dropAllTakesAfterRecording()
                await model.discardTake()
            }
        }

        @Test("a start asked for while the last take finishes begins once that take has, and the last take is kept", .timeLimit(.minutes(1)))
        func startWaitsForTheFinishingTake() async throws {
            let audio = try makeTakeWAV("finishing-take")
            defer { try? FileManager.default.removeItem(at: audio) }
            try await withMocksCleared([.audioSource, .transcriber]) {
                await installMockTranscriber(segments: [(0, 1, "the last take")], gate: MockTranscriberGate())
                let model = makeRecordingModel("start-while-finishing")
                await model.pinModel("openai_whisper-tiny")
                let folder = model.library.libraryURL.appendingPathComponent("fixtures", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let fixture = try makeTakeWAV("next-take", in: folder, prefix: "parola-test")
                await MockAudioSourceRegistry.shared.install(kind: .mic, fixtureURL: fixture)
                model.settings.useStreaming = false
                let gate = FetchGate()
                model.installTestTake(source: .microphone, liveSource: HeldSource(url: audio, gate: gate))
                let last = model.recording?.takeID
                model.stopRecordingAndTranscribe()
                #expect(model.recording?.state == .finishing)

                let starting = Task { try await model.startRecordingFromIntent() }
                await settle()
                #expect(model.recording?.takeID == last)
                await gate.open()
                try await starting.value

                #expect(model.recording?.takeID != last)
                let capturing = await waitUntil { model.recording?.state == .recording }
                #expect(capturing)
                let kept = await landedEntry(model)
                #expect(kept != nil)
                model.dropAllTakesAfterRecording()
                await model.discardTake()
            }
        }
    }
}

@Suite("Start Recording signal wiring")
struct StartRecordingSignalWiringTests {
    private func source(_ name: String) throws -> String {
        let path = #filePath.replacingOccurrences(
            of: "ParolaAppTests/StartRecordingSignalTests.swift",
            with: "ParolaApp/\(name).swift"
        )
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    @Test("the app delegate hears the signal from launch, and the main window no longer does")
    func heardByTheApp() throws {
        #expect(try source("AppDelegate").contains("Self.observeStartRecording(for: model)"))
        #expect(try !source("Views/ContentView").contains("parolaStartRecording"))
    }
}
