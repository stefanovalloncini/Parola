import FluidAudio
import Foundation
import ParolaCore
import os

/// The synthesis a renderer needs from a loaded Supertonic model. The host keeps it resident; the live one
/// wraps `Supertonic3Manager`, tests use a stand-in.
protocol SupertonicBackend: ResidentSpeechEngine {
    func synthesize(text: String, language: String, voice: String) async throws -> [Float]
}

/// Loads Supertonic-3 from the folder that holds its `supertonic-3` directory, so FluidAudio finds every file and never downloads.
final class LiveSupertonicBackend: SupertonicBackend {
    static let sampleRate = Double(Supertonic3Constants.sampleRate)
    private static let silenceBetweenChunks: Float = 0.2

    private let manager: Supertonic3Manager
    private let stylesFolder: URL
    private let styles = OSAllocatedUnfairLock<[String: Supertonic3VoiceStyle]>(initialState: [:])

    private init(manager: Supertonic3Manager, stylesFolder: URL) {
        self.manager = manager
        self.stylesFolder = stylesFolder
    }

    static func load(voicesFolder: URL) async throws -> LiveSupertonicBackend {
        FluidAudioLocalOnly.apply()
        let manager = Supertonic3Manager(
            directory: voicesFolder,
            computeUnits: .cpuAndNeuralEngine,
            vectorEstimator: .aneBucketed(.int4)
        )
        try await manager.initialize()
        return LiveSupertonicBackend(
            manager: manager,
            stylesFolder: voicesFolder
                .appendingPathComponent(Repo.supertonic3.folderName, isDirectory: true)
                .appendingPathComponent("voice_styles", isDirectory: true)
        )
    }

    func synthesize(text: String, language: String, voice: String) async throws -> [Float] {
        let style = try style(named: voice)
        let result = try await manager.synthesize(
            text: text,
            language: language,
            style: style,
            speed: 1,
            silenceDuration: Self.silenceBetweenChunks
        )
        return result.samples
    }

    func unload() async {
        await manager.cleanup()
    }

    private func style(named name: String) throws -> Supertonic3VoiceStyle {
        if let cached = styles.withLock({ $0[name] }) { return cached }
        let loaded = try Supertonic3VoiceStyle.load(from: stylesFolder.appendingPathComponent("\(name).json"))
        styles.withLock { $0[name] = loaded }
        return loaded
    }
}

/// Reads aloud with Supertonic-3: one sentence piece per `synthesize` call, 44.1 kHz mono out. The model comes
/// from the engine host, which unloads it when idle; only one render or prewarm runs at a time.
public actor SupertonicRenderer: EngineHolding {
    public enum Failure: Error, Hashable {
        case notInstalled
        case notASupertonicVoice
        case unsupportedLanguage(String)
    }

    typealias Loader = @Sendable () async throws -> any SupertonicBackend

    static let latinPieceCharacters = 70
    static let cjkPieceCharacters = 57
    static let scalarBudget = 110
    private static let prewarmText = "This is a short sentence to get the voice ready."

    public nonisolated let engine = SpeechEngineKind.supertonic
    public nonisolated let capabilities = SpeechRendererCapabilities(
        languages: Set(VoiceCatalog.supertonicLanguages),
        expandsNumbers: false,
        usesNeuralEngine: true,
        nominalRTF: 0.025,
        maxUnitChars: SupertonicRenderer.latinPieceCharacters,
        maxUnitCharsByLanguage: ["ja": SupertonicRenderer.cjkPieceCharacters, "ko": SupertonicRenderer.cjkPieceCharacters]
    )

    private let host: SpeechEngineHost
    private let isInstalled: @Sendable () -> Bool
    private let load: Loader
    private var current: Task<Result<Void, any Error>, Never>?
    private var held: SpeechEngineHost.Lease?

    public init(host: SpeechEngineHost, voicesFolder: URL, isInstalled: @escaping @Sendable () -> Bool) {
        self.init(host: host, isInstalled: isInstalled) {
            try await LiveSupertonicBackend.load(voicesFolder: voicesFolder)
        }
    }

    init(host: SpeechEngineHost, isInstalled: @escaping @Sendable () -> Bool, load: @escaping Loader) {
        self.host = host
        self.isInstalled = isInstalled
        self.load = load
    }

    // MARK: - SpeechRenderer

    public func render(
        text: String,
        unitID: Int,
        voice: VoiceID,
        language: String
    ) async throws -> AsyncThrowingStream<PCMChunk, any Error> {
        let name = try voiceName(of: voice)
        let code = try supportedCode(for: language)
        guard isInstalled() else { throw Failure.notInstalled }
        await waitForTurn()
        let pieces = Self.pieces(of: text, language: code)
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: PCMChunk.self, throwing: (any Error).self)
        let task = Task<Result<Void, any Error>, Never> {
            do {
                try await self.synthesize(pieces, language: code, voice: name) { samples in
                    continuation.yield(PCMChunk(unitID: unitID, samples: samples, sampleRate: LiveSupertonicBackend.sampleRate))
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
        let task = Task<Result<Void, any Error>, Never> {
            do {
                try await self.synthesize([Self.prewarmText], language: "en", voice: name) { _ in }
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

    // MARK: - Pieces

    /// Sentence pieces within the unit limit for the language, each short enough to fit the model's 128-token window after decomposition.
    static func pieces(of text: String, language: String) -> [String] {
        let limit = language == "ja" || language == "ko" ? cjkPieceCharacters : latinPieceCharacters
        return RenderText.split(text, maxLength: limit)
            .flatMap(fittingWindow)
            .filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    private static func fittingWindow(_ piece: String) -> [String] {
        let scalars = piece.decomposedStringWithCompatibilityMapping.unicodeScalars.count
        guard scalars > scalarBudget, piece.count > 1 else { return [piece] }
        let limit = max(1, min(piece.count - 1, piece.count * scalarBudget / scalars))
        return RenderText.split(piece, maxLength: limit).flatMap(fittingWindow)
    }

    // MARK: - Work

    private func synthesize(
        _ pieces: [String],
        language: String,
        voice: String,
        deliver: @Sendable ([Float]) -> Void
    ) async throws {
        let lease = try await leaseEngine()
        do {
            guard let backend = lease.engine as? any SupertonicBackend else { throw Failure.notInstalled }
            for piece in pieces {
                try Task.checkCancellation()
                deliver(try await backend.synthesize(text: piece, language: language, voice: voice))
            }
        } catch {
            await host.release(lease)
            throw error
        }
        await host.release(lease)
    }

    private func leaseEngine() async throws -> SpeechEngineHost.Lease {
        let load = load
        let isInstalled = isInstalled
        return try await host.lease(pack: VoiceCatalog.supertonicPackID) {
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
        _ = await task.value
    }

    private func voiceName(of voice: VoiceID) throws -> String {
        guard case .neural(let pack, let name) = voice.kind, pack == VoiceCatalog.supertonicPackID else {
            throw Failure.notASupertonicVoice
        }
        return name
    }

    private func supportedCode(for language: String) throws -> String {
        let code = SpokenLanguage.baseCode(language)
        guard capabilities.languages.contains(code) else { throw Failure.unsupportedLanguage(code) }
        return code
    }
}
