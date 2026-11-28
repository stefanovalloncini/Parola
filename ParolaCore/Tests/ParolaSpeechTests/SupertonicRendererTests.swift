import FluidAudio
import Foundation
import Testing
import os
import ParolaCore
@testable import ParolaSpeech

@Suite("SupertonicRenderer")
struct SupertonicRendererTests {
    private final class Backend: SupertonicBackend {
        struct Call: Hashable, Sendable {
            let text: String
            let language: String
            let voice: String
        }

        private let state = OSAllocatedUnfairLock<(calls: [Call], running: Int, peak: Int, unloads: Int)>(
            initialState: ([], 0, 0, 0)
        )
        let started = Awaitable(0)
        let gate: (@Sendable (Int) async -> Void)?

        init(gate: (@Sendable (Int) async -> Void)? = nil) {
            self.gate = gate
        }

        var calls: [Call] { state.withLock { $0.calls } }
        var peakConcurrent: Int { state.withLock { $0.peak } }
        var unloads: Int { state.withLock { $0.unloads } }

        func synthesize(text: String, language: String, voice: String) async throws -> [Float] {
            let index = state.withLock { state -> Int in
                state.calls.append(Call(text: text, language: language, voice: voice))
                state.running += 1
                state.peak = max(state.peak, state.running)
                return state.calls.count
            }
            started.increment()
            defer { state.withLock { $0.running -= 1 } }
            await gate?(index)
            return [Float](repeating: Float(index), count: 4)
        }

        func unload() async {
            state.withLock { $0.unloads += 1 }
        }
    }

    /// Waits on a task the render's cancellation doesn't reach, so a cancelled render still sits in the model call like the real one.
    private static func hold(until signal: TestSignal) async {
        _ = await Task.detached { await signal.wait("the test to release the first piece") }.value
    }

    /// Stays in the model call until the render's own task is cancelled, so the next piece can't start before the cancel lands.
    private static func holdUntilCancelled() async {
        let deadline = ContinuousClock.now + .seconds(60)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private let italian = VoiceID.neural(pack: "supertonic-3", voice: "F1")!

    private func make(
        installed: Bool = true,
        backend: Backend = Backend(),
        failLoad: (any Error)? = nil
    ) -> (renderer: SupertonicRenderer, host: SpeechEngineHost, backend: Backend, loads: OSAllocatedUnfairLock<Int>) {
        let host = SpeechEngineHost(watchesMemoryPressure: false)
        let loads = OSAllocatedUnfairLock(initialState: 0)
        let renderer = SupertonicRenderer(host: host, isInstalled: { installed }) {
            loads.withLock { $0 += 1 }
            if let failLoad { throw failLoad }
            return backend
        }
        return (renderer, host, backend, loads)
    }

    private func collect(_ stream: AsyncThrowingStream<PCMChunk, any Error>) async throws -> [PCMChunk] {
        var chunks: [PCMChunk] = []
        for try await chunk in stream { chunks.append(chunk) }
        return chunks
    }

    // MARK: - Pieces

    @Test("a short sentence is one piece; a long one splits within 70 characters without losing a word")
    func latinPieces() {
        #expect(SupertonicRenderer.pieces(of: "Ciao, come stai?", language: "it") == ["Ciao, come stai?"])
        let long = (1...40).map { "word\($0)" }.joined(separator: " ")
        let pieces = SupertonicRenderer.pieces(of: long, language: "en")
        #expect(pieces.count > 1)
        #expect(pieces.allSatisfy { $0.count <= 70 })
        #expect(pieces.dropLast().allSatisfy { $0.hasSuffix(",") })
        #expect(pieces.joined(separator: " ").replacingOccurrences(of: ",", with: "") == long)
    }

    @Test("Japanese and Korean pieces stay within 57 characters")
    func cjkPieces() {
        let text = String(repeating: "今日はいい天気です。", count: 20)
        for language in ["ja", "ko"] {
            let pieces = SupertonicRenderer.pieces(of: text, language: language)
            #expect(pieces.allSatisfy { $0.count <= 57 }, Comment(rawValue: language))
            #expect(pieces.joined() == text.filter { !$0.isWhitespace }, Comment(rawValue: language))
        }
    }

    @Test("combining-heavy text splits so no piece overflows the model's 128-token window")
    func scalarBudget() {
        let word = "प्रस्तुतीकरण"
        let text = Array(repeating: word, count: 30).joined(separator: " ")
        let pieces = SupertonicRenderer.pieces(of: text, language: "hi")
        #expect(pieces.count > 1)
        #expect(pieces.allSatisfy { $0.decomposedStringWithCompatibilityMapping.unicodeScalars.count <= SupertonicRenderer.scalarBudget })
        #expect(pieces.joined(separator: " ").replacingOccurrences(of: ",", with: "") == text)
    }

    @Test("pieces with no letter or digit are dropped")
    func emptyPieces() {
        #expect(SupertonicRenderer.pieces(of: "... — ...", language: "en").isEmpty)
    }

    @Test("a unit is cut at 70 characters for Latin and 57 for Japanese by the session's own splitter")
    func capabilitiesLimits() {
        let capabilities = SupertonicRenderer(host: SpeechEngineHost(watchesMemoryPressure: false), voicesFolder: URL(filePath: "/nonexistent"), isInstalled: { false }).capabilities
        #expect(capabilities.maxUnitChars(for: "it-IT") == 70)
        #expect(capabilities.maxUnitChars(for: "ja") == 57)
        #expect(capabilities.maxUnitChars(for: "ko-KR") == 57)
        #expect(!capabilities.expandsNumbers && capabilities.usesNeuralEngine)
    }

    // MARK: - Rendering

    @Test("a render yields one 44.1 kHz chunk per piece, in order, and releases the model")
    func rendersPieces() async throws {
        let rig = make()
        let text = (1...40).map { "word\($0)" }.joined(separator: " ")
        let chunks = try await collect(rig.renderer.render(text: text, unitID: 7, voice: italian, language: "en-GB"))
        #expect(chunks.count == rig.backend.calls.count && chunks.count > 1)
        #expect(chunks.allSatisfy { $0.unitID == 7 && $0.sampleRate == 44_100 })
        #expect(rig.backend.calls.allSatisfy { $0.language == "en" && $0.voice == "F1" })
        #expect(rig.backend.calls.map(\.text).joined(separator: " ").replacingOccurrences(of: ",", with: "") == text)
        #expect(await rig.host.leaseCount(of: "supertonic-3") == 0)
        #expect(rig.loads.withLock { $0 } == 1)
    }

    @Test("cancelling between pieces stops before the next piece and frees the lease")
    func cancelBetweenPieces() async throws {
        let backend = Backend { index in if index == 1 { await Self.holdUntilCancelled() } }
        let rig = make(backend: backend)
        let text = (1...40).map { "word\($0)" }.joined(separator: " ")
        let stream = try await rig.renderer.render(text: text, unitID: 0, voice: italian, language: "en")
        let reader = GuardedTask { try await self.collect(stream) }
        await backend.started.wait(atLeast: 1, "the first piece to start")
        let cancelling = GuardedTask { await rig.renderer.cancel() }
        _ = try await cancelling.value("cancel to return")
        await #expect(throws: CancellationError.self) { _ = try await reader.value("the stream to end") }
        #expect(backend.calls.count == 1)
        #expect(await rig.host.leaseCount(of: "supertonic-3") == 0)
    }

    @Test("dropping the stream cancels the render")
    func droppedStream() async throws {
        let backend = Backend { index in if index == 1 { await Self.holdUntilCancelled() } }
        let rig = make(backend: backend)
        let text = (1...40).map { "word\($0)" }.joined(separator: " ")
        let reader = GuardedTask { () -> Int in
            let stream = try await rig.renderer.render(text: text, unitID: 0, voice: italian, language: "en")
            for try await _ in stream { return 1 }
            return 0
        }
        await backend.started.wait(atLeast: 1, "the first piece to start")
        reader.cancel()
        _ = try? await reader.value("the reader to end")
        await rig.renderer.cancel()
        #expect(backend.calls.count == 1)
        #expect(await rig.host.leaseCount(of: "supertonic-3") == 0)
    }

    @Test("a render that arrives while another runs waits for it, so a preview can't fail the reading")
    func waitsForRunningRender() async throws {
        let release = TestSignal()
        let backend = Backend { index in if index == 1 { await Self.hold(until: release) } }
        let rig = make(backend: backend)
        let long = (1...40).map { "word\($0)" }.joined(separator: " ")
        let first = try await rig.renderer.render(text: long, unitID: 1, voice: italian, language: "en")
        let firstReader = GuardedTask { try await self.collect(first) }
        await backend.started.wait(atLeast: 1, "the first render to start")
        let secondStart = GuardedTask { try await rig.renderer.render(text: "Hello there.", unitID: 2, voice: self.italian, language: "en") }
        for _ in 0..<50 { await Task.yield() }
        #expect(!secondStart.isFinished)
        release.fire()
        let finished = try #require(try await firstReader.value("the first render to end"))
        #expect(finished.count > 1)
        let second = try #require(try await secondStart.value("the second render to start"))
        #expect(try await collect(second).map(\.unitID) == [2])
        #expect(backend.peakConcurrent == 1)
    }

    @Test("a pack removed after the render was accepted is caught before the model loads")
    func recheckBeforeLoad() async throws {
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let host = SpeechEngineHost(watchesMemoryPressure: false)
        let loads = OSAllocatedUnfairLock(initialState: 0)
        let renderer = SupertonicRenderer(host: host, isInstalled: { checks.withLock { $0 += 1; return $0 == 1 } }) {
            loads.withLock { $0 += 1 }
            return Backend()
        }
        let stream = try await renderer.render(text: "Hi there.", unitID: 0, voice: italian, language: "en")
        await #expect(throws: SupertonicRenderer.Failure.notInstalled) { _ = try await self.collect(stream) }
        #expect(loads.withLock { $0 } == 0)
        #expect(await host.residentPack == nil)
    }

    @Test("a pack that isn't installed, a foreign voice and an unsupported language fail before the model loads")
    func refusals() async {
        let missing = make(installed: false)
        await #expect(throws: SupertonicRenderer.Failure.notInstalled) {
            _ = try await missing.renderer.render(text: "Hi.", unitID: 0, voice: italian, language: "en")
        }
        await #expect(throws: SupertonicRenderer.Failure.notInstalled) {
            try await missing.renderer.prewarm(voice: italian, language: "en")
        }
        let rig = make()
        let pocket = VoiceID.neural(pack: "pocket-tts-italian", voice: "giovanni")!
        await #expect(throws: SupertonicRenderer.Failure.notASupertonicVoice) {
            _ = try await rig.renderer.render(text: "Ciao.", unitID: 0, voice: pocket, language: "it")
        }
        await #expect(throws: SupertonicRenderer.Failure.notASupertonicVoice) {
            _ = try await rig.renderer.render(text: "Hi.", unitID: 0, voice: .appleAutomatic, language: "en")
        }
        await #expect(throws: SupertonicRenderer.Failure.unsupportedLanguage("zh")) {
            _ = try await rig.renderer.render(text: "你好。", unitID: 0, voice: italian, language: "zh-Hans")
        }
        #expect(missing.loads.withLock { $0 } == 0 && rig.loads.withLock { $0 } == 0)
    }

    @Test("a model that fails to load ends the stream with its error and leaves nothing resident")
    func loadFailure() async throws {
        struct Boom: Error {}
        let rig = make(failLoad: Boom())
        let stream = try await rig.renderer.render(text: "Hi there.", unitID: 0, voice: italian, language: "en")
        await #expect(throws: Boom.self) { _ = try await self.collect(stream) }
        #expect(await rig.host.residentPack == nil)
    }

    @Test("prewarm loads the model and renders one short sentence")
    func prewarm() async throws {
        let rig = make()
        try await rig.renderer.prewarm(voice: italian, language: "it")
        #expect(rig.backend.calls.count == 1)
        #expect(rig.loads.withLock { $0 } == 1)
        #expect(await rig.host.leaseCount(of: "supertonic-3") == 0)
        #expect(await rig.host.residentPack == "supertonic-3")
    }

    // MARK: - FluidAudio

    @Test("loading a complete pack goes straight to the models and never reaches FluidAudio's downloader")
    func completePackDoesNotDownload() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("supertonic-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let repo = folder.appendingPathComponent(Repo.supertonic3.folderName, isDirectory: true)
        for name in ModelNames.Supertonic3.requiredFiles(veVariant: "ane-int4") {
            let url = repo.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if name.hasSuffix(".mlmodelc") {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            } else {
                try Data("[]".utf8).write(to: url)
            }
        }
        do {
            _ = try await LiveSupertonicBackend.load(voicesFolder: folder)
            Issue.record("empty model bundles should not load")
        } catch let error as Supertonic3Error {
            if case .downloadFailed = error { Issue.record("FluidAudio tried to download: \(error)") }
        }
    }
}
