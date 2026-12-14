import FluidAudio
import Foundation
import ParolaCore
import os

/// One run of samples from a Pocket session, tagged with the enqueued text it belongs to.
struct PocketFrame: Sendable {
    let samples: [Float]
    let utteranceIndex: Int?
}

protocol PocketVoiceSession: Sendable {
    func enqueue(_ text: String)
    func finish()
    func cancel() async
    func forEachFrame(_ body: @Sendable (PocketFrame) -> Bool) async throws
}

/// The synthesis a renderer needs from a loaded Pocket pack. The host keeps it resident.
protocol PocketBackend: ResidentSpeechEngine {
    func makeSession(voice: String) async throws -> any PocketVoiceSession
}

struct LivePocketSession: PocketVoiceSession {
    let session: PocketTtsSession

    func enqueue(_ text: String) {
        session.enqueue(text)
    }

    func finish() {
        session.finish()
    }

    func cancel() async {
        await session.cancel()
    }

    func forEachFrame(_ body: @Sendable (PocketFrame) -> Bool) async throws {
        for try await frame in session.frames {
            guard body(PocketFrame(samples: frame.samples, utteranceIndex: frame.utteranceIndex)) else { return }
        }
    }
}

/// Loads one Pocket pack from `<voices>/FluidInference/pocket-tts-<id>`, where the installer put every file, so FluidAudio never downloads.
final class LivePocketBackend: PocketBackend {
    static let sampleRate = Double(PocketTtsConstants.audioSampleRate)

    private let manager: PocketTtsManager

    private init(manager: PocketTtsManager) {
        self.manager = manager
    }

    static func load(directory: URL, language: PocketTtsLanguage, defaultVoice: String) async throws -> LivePocketBackend {
        FluidAudioLocalOnly.apply()
        let manager = PocketTtsManager(defaultVoice: defaultVoice, language: language, directory: directory, precision: .int8)
        try await manager.initialize()
        return LivePocketBackend(manager: manager)
    }

    func makeSession(voice: String) async throws -> any PocketVoiceSession {
        LivePocketSession(session: try await manager.makeSession(voice: voice))
    }

    func unload() async {
        await manager.cleanup()
    }
}

/// Maps FluidAudio's ordinal for each enqueued text to its unit; a session skips empty text, so the table does too.
struct PocketOrdinals: Equatable {
    private var unitIDs: [Int] = []

    @discardableResult
    mutating func enqueue(unitID: Int, text: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        unitIDs.append(unitID)
        return true
    }

    func unitID(forOrdinal ordinal: Int?) -> Int? {
        guard let ordinal, unitIDs.indices.contains(ordinal) else { return nil }
        return unitIDs[ordinal]
    }
}

/// Drops frames of a silent stall past `silentFramesKept` and remembers the loudest frame seen, so a render that never spoke can be retried.
final class PocketFrameGate: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (silentRun: 0, peak: Float(0)))

    var peak: Float { state.withLock { $0.peak } }

    func admits(_ frame: PocketFrame) -> Bool {
        let framePeak = frame.samples.reduce(Float(0)) { max($0, abs($1)) }
        return state.withLock { state in
            state.peak = max(state.peak, framePeak)
            guard framePeak < PocketRenderer.silentPeak else {
                state.silentRun = 0
                return true
            }
            state.silentRun += 1
            return state.silentRun <= PocketRenderer.silentFramesKept
        }
    }
}

/// Reads aloud with one Pocket TTS language pack: a native voice, 24 kHz mono out. The model comes from the
/// engine host; a render opens a session on it, enqueues the text, finishes it and streams the frames.
public actor PocketRenderer: EngineHolding {
    public enum Failure: Error, Hashable {
        case notInstalled
        case notAPocketVoice
        case unsupportedLanguage(String)
        case noAudio
    }

    typealias Loader = @Sendable () async throws -> any PocketBackend

    static let unitCharacters = 400
    static let silentPeak: Float = 0.003
    static let silentFramesKept = 10
    static let dropoutPeak: Float = 0.05

    static let languages: [String: PocketTtsLanguage] = [
        "pocket-tts-italian": .italian,
        "pocket-tts-english": .english2026Apr,
        "pocket-tts-spanish": .spanish,
        "pocket-tts-german": .german,
        "pocket-tts-portuguese": .portuguese,
        "pocket-tts-french": .french24L,
    ]

    static let speedSentences: [String: [String]] = [
        "fr": [
            "Le comité a examiné la proposition pendant plusieurs heures avant de décider que le projet pouvait avancer,",
            "à condition que les problèmes de budget soient réglés avant la fin du trimestre, comme prévu.",
            "Nous vous remercions de votre patience et nous reviendrons vers vous dès que possible.",
        ],
    ]

    public nonisolated let engine = SpeechEngineKind.pocket
    public nonisolated let capabilities: SpeechRendererCapabilities
    public nonisolated let packID: String

    private let host: SpeechEngineHost
    private let isInstalled: @Sendable () -> Bool
    private let load: Loader
    private let languageCode: String
    private let defaultVoice: String
    private let voiceNames: Set<String>
    private var current: Task<Result<Void, any Error>, Never>?
    private var activeSession: (any PocketVoiceSession)?
    private var held: SpeechEngineHost.Lease?

    public init?(pack: VoicePack, host: SpeechEngineHost, voicesFolder: URL, isInstalled: @escaping @Sendable () -> Bool) {
        guard let language = Self.languages[pack.id], let voice = Self.defaultVoice(of: pack) else { return nil }
        let directory = voicesFolder.appendingPathComponent(pack.id, isDirectory: true)
        self.init(pack: pack, host: host, isInstalled: isInstalled) {
            try await LivePocketBackend.load(directory: directory, language: language, defaultVoice: voice)
        }
    }

    init?(pack: VoicePack, host: SpeechEngineHost, isInstalled: @escaping @Sendable () -> Bool, load: @escaping Loader) {
        guard let code = pack.voicesByLanguage.keys.first, let voice = Self.defaultVoice(of: pack) else { return nil }
        self.host = host
        self.isInstalled = isInstalled
        self.load = load
        self.packID = pack.id
        self.languageCode = code
        self.defaultVoice = voice
        self.voiceNames = Set(pack.voicesByLanguage.values.joined().compactMap { option -> String? in
            guard case .neural(_, let name) = option.id.kind else { return nil }
            return name
        })
        self.capabilities = SpeechRendererCapabilities(
            languages: [code],
            expandsNumbers: false,
            usesNeuralEngine: true,
            nominalRTF: pack.id == "pocket-tts-french" ? 0.8 : 0.4,
            maxUnitChars: Self.unitCharacters
        )
    }

    private static func defaultVoice(of pack: VoicePack) -> String? {
        guard let option = pack.voicesByLanguage.values.first?.first, case .neural(_, let name) = option.id.kind else { return nil }
        return name
    }

    // MARK: - SpeechRenderer

    public func render(
        text: String,
        unitID: Int,
        voice: VoiceID,
        language: String
    ) async throws -> AsyncThrowingStream<PCMChunk, any Error> {
        try await render(units: [(unitID, text)], voice: voice, language: language)
    }

    func render(
        units: [(id: Int, text: String)],
        voice: VoiceID,
        language: String
    ) async throws -> AsyncThrowingStream<PCMChunk, any Error> {
        let name = try voiceName(of: voice)
        try checkLanguage(language)
        guard isInstalled() else { throw Failure.notInstalled }
        await waitForTurn()
        var ordinals = PocketOrdinals()
        let texts = units.filter { ordinals.enqueue(unitID: $0.id, text: $0.text) }.map(\.text)
        let table = ordinals
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: PCMChunk.self, throwing: (any Error).self)
        guard !texts.isEmpty else {
            continuation.finish()
            return stream
        }
        let task = Task<Result<Void, any Error>, Never> {
            do {
                try await self.speak(texts, voice: name) { frame in
                    guard let unitID = table.unitID(forOrdinal: frame.utteranceIndex) else { return }
                    continuation.yield(PCMChunk(unitID: unitID, samples: frame.samples, sampleRate: LivePocketBackend.sampleRate))
                }
                continuation.finish()
                return .success(())
            } catch {
                continuation.finish(throwing: error)
                return .failure(error)
            }
        }
        current = task
        continuation.onTermination = { termination in
            if case .cancelled = termination { task.cancel() }
        }
        return stream
    }

    public func cancel() async {
        await stopCurrent()
    }

    public func prewarm(voice: VoiceID, language: String) async throws {
        let name = try voiceName(of: voice)
        guard isInstalled() else { throw Failure.notInstalled }
        await waitForTurn()
        let sentence = VoicePreviews.sentences[languageCode] ?? ""
        let task = Task<Result<Void, any Error>, Never> {
            do {
                try await self.speak([sentence], voice: name, stopAfterFirstFrame: true) { _ in }
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        current = task
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        try result.get()
    }

    /// Render time over audio time for three fixed sentences, the median so one slow render doesn't decide it.
    /// Run it after the first load, which compiles the model and would count as render time.
    public func measureSpeed(voice: VoiceID, language: String) async throws -> Double {
        let code = SpokenLanguage.baseCode(language)
        guard code == languageCode, let texts = Self.speedSentences[code] else { throw Failure.unsupportedLanguage(code) }
        let lease = try await leaseEngine()
        do {
            var factors: [Double] = []
            for (index, text) in texts.enumerated() {
                let stream = try await render(text: text, unitID: index, voice: voice, language: code)
                let started = ContinuousClock.now
                var audio = 0.0
                for try await chunk in stream {
                    audio += chunk.duration
                }
                guard audio > 0 else { throw Failure.noAudio }
                factors.append((ContinuousClock.now - started).secondsValue / audio)
            }
            await host.release(lease)
            return Self.median(factors)
        } catch {
            await host.release(lease)
            throw error
        }
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    // MARK: - EngineHolding

    public func holdEngine() async throws {
        guard held == nil else { return }
        let lease = try await leaseEngine()
        if held == nil {
            held = lease
        } else {
            await host.release(lease)
        }
    }

    public func releaseEngine() async {
        guard let lease = held else { return }
        held = nil
        await host.release(lease)
    }

    // MARK: - Work

    private func speak(
        _ texts: [String],
        voice: String,
        stopAfterFirstFrame: Bool = false,
        deliver: @Sendable (PocketFrame) -> Void
    ) async throws {
        let lease = try await leaseEngine()
        var session: (any PocketVoiceSession)?
        do {
            guard let backend = lease.engine as? any PocketBackend else { throw Failure.notInstalled }
            var attempts = 0
            while true {
                attempts += 1
                let opened = try await backend.makeSession(voice: voice)
                session = opened
                activeSession = opened
                for text in texts { opened.enqueue(text) }
                opened.finish()
                try Task.checkCancellation()
                let gate = PocketFrameGate()
                try await opened.forEachFrame { frame in
                    guard gate.admits(frame) else { return true }
                    deliver(frame)
                    return !stopAfterFirstFrame
                }
                try Task.checkCancellation()
                await opened.cancel()
                guard !stopAfterFirstFrame, attempts == 1, gate.peak < Self.dropoutPeak else { break }
            }
        } catch {
            await settle(session, lease)
            throw error
        }
        await settle(session, lease)
    }

    private func settle(_ session: (any PocketVoiceSession)?, _ lease: SpeechEngineHost.Lease) async {
        await session?.cancel()
        activeSession = nil
        await host.release(lease)
    }

    private func leaseEngine() async throws -> SpeechEngineHost.Lease {
        let load = load
        let isInstalled = isInstalled
        return try await host.lease(pack: packID) {
            guard isInstalled() else { throw Failure.notInstalled }
            return try await load()
        }
    }

    /// A render or prewarm that arrives while another runs waits for it; only `cancel()` stops one.
    private func waitForTurn() async {
        while let running = current {
            _ = await running.value
            if current == running { current = nil }
        }
    }

    private func stopCurrent() async {
        guard let task = current else { return }
        current = nil
        task.cancel()
        await activeSession?.cancel()
        _ = await task.value
    }

    private func voiceName(of voice: VoiceID) throws -> String {
        guard case .neural(let pack, let name) = voice.kind, pack == packID, voiceNames.contains(name) else {
            throw Failure.notAPocketVoice
        }
        return name
    }

    private func checkLanguage(_ language: String) throws {
        let code = SpokenLanguage.baseCode(language)
        guard code == languageCode else { throw Failure.unsupportedLanguage(code) }
    }
}
