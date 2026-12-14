import FluidAudio
import Foundation
import Testing
import os
import ParolaCore
@testable import ParolaSpeech

@Suite("PocketRenderer")
struct PocketRendererTests {
    private final class Session: PocketVoiceSession {
        private struct State {
            var texts: [String] = []
            var events: [String] = []
            var cancels = 0
        }

        private let state = OSAllocatedUnfairLock(initialState: State())
        private let framesPerText: Int
        private let samplesPerFrame: Int
        private let level: @Sendable (Int) -> Float
        private let frameGate: (@Sendable (Int) async -> Void)?
        private let indexOverride: (@Sendable (Int) -> Int?)?
        let framesSent = Awaitable(0)

        init(
            framesPerText: Int,
            samplesPerFrame: Int,
            level: @escaping @Sendable (Int) -> Float,
            frameGate: (@Sendable (Int) async -> Void)?,
            indexOverride: (@Sendable (Int) -> Int?)?
        ) {
            self.framesPerText = framesPerText
            self.samplesPerFrame = samplesPerFrame
            self.level = level
            self.frameGate = frameGate
            self.indexOverride = indexOverride
        }

        var texts: [String] { state.withLock { $0.texts } }
        var events: [String] { state.withLock { $0.events } }
        var cancels: Int { state.withLock { $0.cancels } }

        func enqueue(_ text: String) {
            state.withLock {
                $0.events.append("enqueue")
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { $0.texts.append(text) }
            }
        }

        func finish() {
            state.withLock { $0.events.append("finish") }
        }

        func cancel() async {
            state.withLock { $0.cancels += 1 }
        }

        func forEachFrame(_ body: @Sendable (PocketFrame) -> Bool) async throws {
            var sent = 0
            for ordinal in texts.indices {
                for _ in 0..<framesPerText {
                    try Task.checkCancellation()
                    if state.withLock({ $0.cancels }) > 0 { return }
                    sent += 1
                    await frameGate?(sent)
                    let index: Int? = if let indexOverride { indexOverride(sent) } else { ordinal }
                    let wanted = body(PocketFrame(samples: [Float](repeating: level(sent), count: samplesPerFrame), utteranceIndex: index))
                    let delivered = sent
                    framesSent.update { $0 = delivered }
                    guard wanted else { return }
                }
            }
        }
    }

    private final class Backend: PocketBackend {
        private let sessions = OSAllocatedUnfairLock<[Session]>(initialState: [])
        let framesPerText: Int
        let samplesPerFrame: Int
        let level: @Sendable (Int, Int) -> Float
        let frameGate: (@Sendable (Int) async -> Void)?
        let indexOverride: (@Sendable (Int) -> Int?)?
        let unloads = OSAllocatedUnfairLock(initialState: 0)

        init(
            framesPerText: Int = 2,
            samplesPerFrame: Int = 1,
            level: @escaping @Sendable (Int, Int) -> Float = { _, _ in 0.5 },
            frameGate: (@Sendable (Int) async -> Void)? = nil,
            indexOverride: (@Sendable (Int) -> Int?)? = nil
        ) {
            self.framesPerText = framesPerText
            self.samplesPerFrame = samplesPerFrame
            self.level = level
            self.frameGate = frameGate
            self.indexOverride = indexOverride
        }

        var made: [Session] { sessions.withLock { $0 } }

        func makeSession(voice: String) async throws -> any PocketVoiceSession {
            let number = sessions.withLock { $0.count + 1 }
            let level = level
            let session = Session(
                framesPerText: framesPerText, samplesPerFrame: samplesPerFrame, level: { level(number, $0) },
                frameGate: frameGate, indexOverride: indexOverride
            )
            sessions.withLock { $0.append(session) }
            return session
        }

        func unload() async {
            unloads.withLock { $0 += 1 }
        }
    }

    private static func hold(until signal: TestSignal) async {
        _ = await Task.detached { await signal.wait("the test to release the frame") }.value
    }

    private let giovanni = VoiceID.neural(pack: "pocket-tts-italian", voice: "giovanni")!
    private let pack = VoiceCatalog.pocketPacks[0]

    private func make(
        pack: VoicePack? = nil,
        host: SpeechEngineHost = SpeechEngineHost(watchesMemoryPressure: false),
        installed: Bool = true,
        backend: Backend = Backend()
    ) -> (renderer: PocketRenderer, host: SpeechEngineHost, backend: Backend, loads: OSAllocatedUnfairLock<Int>) {
        let loads = OSAllocatedUnfairLock(initialState: 0)
        let renderer = PocketRenderer(pack: pack ?? self.pack, host: host, isInstalled: { installed }) {
            loads.withLock { $0 += 1 }
            return backend
        }!
        return (renderer, host, backend, loads)
    }

    private func collect(_ stream: AsyncThrowingStream<PCMChunk, any Error>) async throws -> [PCMChunk] {
        var chunks: [PCMChunk] = []
        for try await chunk in stream { chunks.append(chunk) }
        return chunks
    }

    // MARK: - Ordinals

    @Test("empty and whitespace-only text never gets an ordinal, so the table follows the session's own count")
    func ordinalTable() {
        var table = PocketOrdinals()
        let accepted = [
            table.enqueue(unitID: 4, text: "Uno."), table.enqueue(unitID: 5, text: ""),
            table.enqueue(unitID: 6, text: " \n "), table.enqueue(unitID: 7, text: "Tre."),
        ]
        let finished = table
        #expect(accepted == [true, false, false, true])
        #expect([0, 1, 2, nil].map { finished.unitID(forOrdinal: $0) } == [4, 7, nil, nil])
        #expect(finished.unitID(forOrdinal: -1) == nil)
    }

    @Test("frames reach the unit they were enqueued for, with empty units skipped and finish after the last text")
    func ordinalMapping() async throws {
        let rig = make()
        let units = [(id: 10, text: "Uno."), (id: 11, text: "  "), (id: 12, text: "Tre."), (id: 13, text: "")]
        let stream = try await rig.renderer.render(units: units, voice: giovanni, language: "it")
        let chunks = try await collect(stream)
        #expect(chunks.map(\.unitID) == [10, 10, 12, 12])
        #expect(chunks.allSatisfy { $0.sampleRate == 24_000 })
        let session = try #require(rig.backend.made.first)
        #expect(rig.backend.made.count == 1)
        #expect(session.texts == ["Uno.", "Tre."])
        #expect(session.events == ["enqueue", "enqueue", "finish"])
    }

    @Test("a frame with no ordinal or one nobody enqueued is dropped")
    func strayFrames() async throws {
        let backend = Backend(framesPerText: 4, indexOverride: { sent in [0, nil, 5, 0][sent - 1] })
        let rig = make(backend: backend)
        let chunks = try await collect(rig.renderer.render(text: "Ciao.", unitID: 3, voice: giovanni, language: "it"))
        #expect(chunks.map(\.unitID) == [3, 3])
    }

    @Test("a render yields the unit's frames under its own id and gives the lease and the session back")
    func singleUnit() async throws {
        let rig = make()
        let chunks = try await collect(rig.renderer.render(text: "Ciao, come stai?", unitID: 7, voice: giovanni, language: "it-IT"))
        #expect(chunks.map(\.unitID) == [7, 7])
        #expect((rig.backend.made.first?.cancels ?? 0) >= 1)
        #expect(await rig.host.leaseCount(of: "pocket-tts-italian") == 0)
        #expect(rig.loads.withLock { $0 } == 1)
    }

    @Test("text with nothing to say finishes at once without loading the model")
    func emptyText() async throws {
        let rig = make()
        #expect(try await collect(rig.renderer.render(text: "  ", unitID: 0, voice: giovanni, language: "it")).isEmpty)
        #expect(rig.loads.withLock { $0 } == 0)
        #expect(rig.backend.made.isEmpty)
    }

    // MARK: - Cancel

    @Test("cancelling mid-unit cancels the session, ends the stream and frees the lease")
    func cancelMidUnit() async throws {
        let release = TestSignal()
        let reached = TestSignal()
        let backend = Backend(framesPerText: 6, frameGate: { sent in
            guard sent == 2 else { return }
            reached.fire()
            await Self.hold(until: release)
        })
        let rig = make(backend: backend)
        let stream = try await rig.renderer.render(text: "Una frase lunga.", unitID: 0, voice: giovanni, language: "it")
        let reader = GuardedTask { try await self.collect(stream) }
        await reached.wait("the second frame to be reached")
        let cancelling = GuardedTask { await rig.renderer.cancel() }
        release.fire()
        _ = try await cancelling.value("cancel to return")
        await #expect(throws: CancellationError.self) { _ = try await reader.value("the stream to end") }
        let session = try #require(backend.made.first)
        #expect(session.cancels >= 1)
        #expect(session.framesSent.value < 6)
        #expect(await rig.host.leaseCount(of: "pocket-tts-italian") == 0)
    }

    @Test("dropping the stream cancels the render")
    func droppedStream() async throws {
        let release = TestSignal()
        let reached = TestSignal()
        let backend = Backend(framesPerText: 6, frameGate: { sent in
            guard sent == 2 else { return }
            reached.fire()
            await Self.hold(until: release)
        })
        let rig = make(backend: backend)
        let reader = GuardedTask { () -> Int in
            let stream = try await rig.renderer.render(text: "Una frase lunga.", unitID: 0, voice: self.giovanni, language: "it")
            for try await _ in stream {}
            return 0
        }
        await reached.wait("the second frame to be reached")
        reader.cancel()
        release.fire()
        _ = try? await reader.value("the reader to end")
        await rig.renderer.cancel()
        #expect(await rig.host.leaseCount(of: "pocket-tts-italian") == 0)
    }

    // MARK: - Model failures

    @Test("a silent stall keeps 0.8 s of silence and drops the rest until the voice comes back")
    func stallCap() async throws {
        let backend = Backend(framesPerText: 22, level: { _, frame in (5...19).contains(frame) ? 0 : 0.5 })
        let rig = make(backend: backend)
        let chunks = try await collect(rig.renderer.render(text: "Una frase.", unitID: 1, voice: giovanni, language: "it"))
        #expect(chunks.count == 22 - 5)
        #expect(backend.made.count == 1)
    }

    @Test("a unit that never speaks is rendered once more with a fresh session, and only once")
    func dropoutRetry() async throws {
        let silentFirst = Backend(level: { session, _ in session == 1 ? 0.01 : 0.5 })
        let rig = make(backend: silentFirst)
        let chunks = try await collect(rig.renderer.render(text: "Gracias.", unitID: 1, voice: giovanni, language: "it"))
        #expect(silentFirst.made.count == 2)
        #expect(chunks.count == 4)
        #expect(await rig.host.leaseCount(of: "pocket-tts-italian") == 0)

        let alwaysSilent = Backend(level: { _, _ in 0 })
        let again = make(backend: alwaysSilent)
        _ = try await collect(again.renderer.render(text: "Gracias.", unitID: 1, voice: giovanni, language: "it"))
        #expect(alwaysSilent.made.count == 2)

        let warm = make(backend: Backend(level: { _, _ in 0 }))
        try await warm.renderer.prewarm(voice: giovanni, language: "it")
        #expect(warm.backend.made.count == 1)
    }

    // MARK: - Refusals and loading

    @Test("a missing pack, a foreign voice and another language fail before the model loads")
    func refusals() async {
        let missing = make(installed: false)
        await #expect(throws: PocketRenderer.Failure.notInstalled) {
            _ = try await missing.renderer.render(text: "Ciao.", unitID: 0, voice: giovanni, language: "it")
        }
        await #expect(throws: PocketRenderer.Failure.notInstalled) {
            try await missing.renderer.prewarm(voice: giovanni, language: "it")
        }
        let rig = make()
        await #expect(throws: PocketRenderer.Failure.notAPocketVoice) {
            _ = try await rig.renderer.render(text: "Hi.", unitID: 0, voice: VoiceID.neural(pack: "supertonic-3", voice: "F1")!, language: "it")
        }
        await #expect(throws: PocketRenderer.Failure.notAPocketVoice) {
            _ = try await rig.renderer.render(text: "Hi.", unitID: 0, voice: VoiceID.neural(pack: "pocket-tts-english", voice: "alba")!, language: "it")
        }
        await #expect(throws: PocketRenderer.Failure.notAPocketVoice) {
            _ = try await rig.renderer.render(text: "Hi.", unitID: 0, voice: VoiceID.neural(pack: "pocket-tts-italian", voice: "alba")!, language: "it")
        }
        await #expect(throws: PocketRenderer.Failure.unsupportedLanguage("en")) {
            _ = try await rig.renderer.render(text: "Hi.", unitID: 0, voice: giovanni, language: "en-GB")
        }
        #expect(missing.loads.withLock { $0 } == 0 && rig.loads.withLock { $0 } == 0)
    }

    @Test("a model that fails to load ends the stream with its error and leaves nothing resident")
    func loadFailure() async throws {
        struct Boom: Error {}
        let host = SpeechEngineHost(watchesMemoryPressure: false)
        let renderer = PocketRenderer(pack: pack, host: host, isInstalled: { true }) { throw Boom() }!
        let stream = try await renderer.render(text: "Ciao.", unitID: 0, voice: giovanni, language: "it")
        await #expect(throws: Boom.self) { _ = try await self.collect(stream) }
        #expect(await host.residentPack == nil)
    }

    @Test("prewarm loads the pack, takes one frame and lets the session go")
    func prewarm() async throws {
        let rig = make()
        try await rig.renderer.prewarm(voice: giovanni, language: "it")
        let session = try #require(rig.backend.made.first)
        #expect(session.framesSent.value == 1)
        #expect(session.cancels >= 1)
        #expect(await rig.host.leaseCount(of: "pocket-tts-italian") == 0)
        #expect(await rig.host.residentPack == "pocket-tts-italian")
    }

    @Test("a render that arrives while another runs waits for it")
    func waitsForRunningRender() async throws {
        let release = TestSignal()
        let reached = TestSignal()
        let backend = Backend(framesPerText: 2, frameGate: { sent in
            guard sent == 1 else { return }
            reached.fire()
            await Self.hold(until: release)
        })
        let rig = make(backend: backend)
        let first = try await rig.renderer.render(text: "Prima.", unitID: 1, voice: giovanni, language: "it")
        let firstReader = GuardedTask { try await self.collect(first) }
        await reached.wait("the first frame to be reached")
        let secondStart = GuardedTask { try await rig.renderer.render(text: "Seconda.", unitID: 2, voice: self.giovanni, language: "it") }
        for _ in 0..<50 { await Task.yield() }
        #expect(!secondStart.isFinished)
        release.fire()
        _ = try await firstReader.value("the first render to end")
        let second = try #require(try await secondStart.value("the second render to start"))
        #expect(try await collect(second).map(\.unitID) == [2, 2])
    }

    // MARK: - Speed

    @Test("the speed check is the median of three renders, and only French has sentences for it")
    func speedCheck() async throws {
        #expect(PocketRenderer.median([0.9, 0.3, 0.5]) == 0.5)
        #expect(PocketRenderer.median([0.25, 0.75]) == 0.5)
        let french = VoiceCatalog.pocketPacks[5]
        let estelle = VoiceID.neural(pack: french.id, voice: "estelle")!
        let backend = Backend(framesPerText: 2, samplesPerFrame: 24_000)
        let rig = make(pack: french, backend: backend)
        let factor = try await rig.renderer.measureSpeed(voice: estelle, language: "fr-FR")
        #expect(factor >= 0 && factor < 0.5)
        #expect(backend.made.count == 3)
        let italian = make()
        await #expect(throws: PocketRenderer.Failure.unsupportedLanguage("it")) {
            _ = try await italian.renderer.measureSpeed(voice: giovanni, language: "it")
        }
    }

    // MARK: - Engine sharing

    @Test("a preview of another pack waits for a reading's hold, and the pack comes back once the preview ends")
    func previewWaitsForHold() async throws {
        let host = SpeechEngineHost(watchesMemoryPressure: false)
        let reading = make(host: host)
        let english = VoiceCatalog.pocketPacks[1]
        let preview = make(pack: english, host: host)
        try await reading.renderer.holdEngine()

        let alba = VoiceID.neural(pack: english.id, voice: "alba")!
        let stream = try await preview.renderer.render(text: "Hello.", unitID: 0, voice: alba, language: "en")
        let reader = GuardedTask { try await self.collect(stream) }
        for _ in 0..<50 { await Task.yield() }
        #expect(!reader.isFinished)
        #expect(await host.residentPack == "pocket-tts-italian")

        await reading.renderer.releaseEngine()
        #expect(try await reader.value("the preview to finish")?.count == 2)
        #expect(await host.residentPack == "pocket-tts-english")

        try await reading.renderer.holdEngine()
        #expect(await host.leaseCount(of: "pocket-tts-italian") == 1)
        await reading.renderer.releaseEngine()
    }

    // MARK: - FluidAudio

    @Test("loading a complete pack goes straight to the models and never reaches FluidAudio's downloader")
    func completePackDoesNotDownload() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder
            .appendingPathComponent(PocketTtsConstants.defaultModelsSubdirectory)
            .appendingPathComponent(Repo.pocketTts.folderName)
            .appendingPathComponent(PocketTtsLanguage.italian.repoSubdirectory)
        for name in ModelNames.PocketTTS.requiredModels(precision: .int8, placement: .gpu) {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data().write(to: root.appendingPathComponent("\(ModelNames.PocketTTS.constantsBinDir)/bos_before_voice.bin"))
        do {
            _ = try await LivePocketBackend.load(directory: folder, language: .italian, defaultVoice: "giovanni")
            Issue.record("empty model bundles should not load")
        } catch let error as PocketTTSError {
            if case .downloadFailed = error { Issue.record("FluidAudio tried to download: \(error)") }
        } catch {
            #expect(!(error is DownloadError), "FluidAudio went to its downloader: \(error)")
        }
    }

    @Test("a 24-layer pack loads without fetching the voice-cloning files Parola never installs")
    func frenchPackFetchesNothing() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let repo = folder
            .appendingPathComponent(PocketTtsConstants.defaultModelsSubdirectory)
            .appendingPathComponent(Repo.pocketTts.folderName)
        let root = repo.appendingPathComponent(PocketTtsLanguage.french24L.repoSubdirectory)
        for name in ModelNames.PocketTTS.requiredModels(precision: .int8, placement: .gpu) {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let constants = root.appendingPathComponent(ModelNames.PocketTTS.constantsBinDir)
        try Data().write(to: constants.appendingPathComponent("bos_before_voice.bin"))
        let before = FileManager.default.subpaths(atPath: folder.path)?.sorted()

        _ = try? await LivePocketBackend.load(directory: folder, language: .french24L, defaultVoice: "estelle")
        let cloningFileURL = try ModelRegistry.resolveModel(Repo.pocketTts.remotePath, ModelNames.PocketTTS.encoderRecoverPinvFile)

        #expect(!FileManager.default.fileExists(atPath: constants.appendingPathComponent(ModelNames.PocketTTS.speakerProjWeightFile).path))
        #expect(!FileManager.default.fileExists(atPath: repo.appendingPathComponent(ModelNames.PocketTTS.encoderRecoverPinvFile).path))
        #expect(FileManager.default.subpaths(atPath: folder.path)?.sorted() == before)
        #expect(cloningFileURL.isFileURL, "FluidAudio would fetch \(cloningFileURL)")
    }

    @Test("every Pocket pack has a renderer language that matches the folder its files install under")
    func languageTable() throws {
        for pack in VoiceCatalog.pocketPacks {
            let language = try #require(PocketRenderer.languages[pack.id], Comment(rawValue: pack.id))
            let part = try #require(pack.parts.first)
            #expect(part.include.allSatisfy { $0.hasPrefix(language.repoSubdirectory + "/") }, Comment(rawValue: pack.id))
            #expect(PocketRenderer(pack: pack, host: SpeechEngineHost(watchesMemoryPressure: false), voicesFolder: URL(filePath: "/nonexistent"), isInstalled: { false }) != nil)
        }
        #expect(PocketRenderer(pack: VoiceCatalog.supertonic, host: SpeechEngineHost(watchesMemoryPressure: false), voicesFolder: URL(filePath: "/nonexistent"), isInstalled: { false }) == nil)
    }

    @Test("a unit is cut at 400 characters and FluidAudio splits the rest")
    func capabilities() {
        let capabilities = make().renderer.capabilities
        #expect(capabilities.maxUnitChars(for: "it-IT") == 400)
        #expect(capabilities.languages == ["it"])
        #expect(!capabilities.expandsNumbers && capabilities.usesNeuralEngine)
    }
}
