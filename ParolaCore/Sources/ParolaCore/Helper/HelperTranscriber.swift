import Foundation
import os

/// An engine that runs in the helper process, answering the same calls as the engine would in the app. It runs the engine
/// in the app instead when no helper can start.
final class HelperTranscriber: Transcriber {
    static var engineID: EngineID { EngineID("helper") }
    static var capabilities: EngineCapabilities {
        EngineCapabilities(
            supportedLanguages: .all,
            supportsTranslate: true,
            supportsInitialPrompt: true,
            supportsWordTimestamps: true,
            supportsDiarization: true
        )
    }

    private struct State {
        var local: (any Transcriber)?
        var wanted: String?
        var loaded: (model: String, channel: Int)?
    }

    private let engine: EngineID
    private let store: ModelStore
    private let link: EngineHelperLink
    private let owner: Int
    private let makeLocal: @Sendable () -> any Transcriber
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(engine: EngineID, store: ModelStore, link: EngineHelperLink, local: @escaping @Sendable () -> any Transcriber) {
        self.engine = engine
        self.store = store
        self.link = link
        self.owner = link.newOwner()
        self.makeLocal = local
    }

    deinit {
        link.release(owner)
    }

    func load(model: String) async throws {
        state.withLock { $0.wanted = model }
        if let local = localWhenUnavailable() { return try await local.load(model: model) }
        do {
            let outcome = try await link.run(.loadSpeechModel(owner: owner, engine: engine, model: model, models: store.directory))
            state.withLock { $0.loaded = (model, outcome.channel) }
        } catch is HelperUnavailable {
            try await useLocal().load(model: model)
        } catch is HelperStopped {
            throw EngineHelperError.transcriptionStopped
        }
    }

    func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
        guard let model = state.withLock({ $0.wanted }) else { throw ParolaError.transcriptionFailed(FixedFailureText.engineModelNotLoaded) }
        if let local = localWhenUnavailable() { return try await local.transcribe(url: url, options: options, handlers: handlers) }
        handlers.onStage?(.preparingAudio)
        handlers.onPreparing?(0)
        let preparing = handlers.onPreparing
        let lost = LostAudio()
        let audio = try await HelperAudio.copy(of: url, into: link.audioFolder, lost: lost) { preparing?($0 * Self.copyShare) }
        defer { HelperAudio.discard(audio) }
        let work = HelperWork.transcribe(owner: owner, engine: engine, model: model, models: store.directory, file: audio, options: options)
        do {
            let outcome = try await runTwiceIfStopped(work, handlers: handlers)
            state.withLock { $0.loaded = (model, outcome.channel) }
            guard var transcript = outcome.transcript else { throw ParolaError.transcriptionFailed(FixedFailureText.noResults) }
            if transcript.sourceURL == audio { transcript.sourceURL = url }
            transcript.skippedAudio = SkippedAudio.joined(transcript.skippedAudio, lost.skipped)
            return transcript
        } catch is HelperUnavailable {
            let local = useLocal()
            try await local.load(model: model)
            return try await local.transcribe(url: url, options: options, handlers: handlers)
        } catch is HelperStopped {
            throw EngineHelperError.transcriptionStopped
        }
    }

    /// Runs `work` once more from its beginning when the helper ends under it: Core ML can crash hours into a long file, and a second run
    /// rarely does. `preparingAudio` tells the front end to begin again.
    private func runTwiceIfStopped(_ work: HelperWork, handlers: TranscribeHandlers) async throws -> EngineHelperLink.Outcome {
        do {
            return try await link.run(work) { Self.deliver($0, to: handlers) }
        } catch is HelperStopped {
            ParolaLog.notice(.models, "the helper process ended during a transcription; running it once more")
            handlers.onStage?(.preparingAudio)
            return try await link.run(work) { Self.deliver($0, to: handlers) }
        }
    }

    func unload() async {
        let local = state.withLock { state in
            state.loaded = nil
            return state.local
        }
        if let local { return await local.unload() }
        _ = try? await link.runIfRunning(.unloadSpeechModel(owner: owner))
    }

    func loadedModelName() async -> String? {
        let (local, loaded) = state.withLock { ($0.local, $0.loaded) }
        if let local { return await local.loadedModelName() }
        guard let loaded, link.isRunning(loaded.channel) else { return nil }
        return loaded.model
    }

    func cancelInFlight() async {
        if let local = state.withLock({ $0.local }) { return await local.cancelInFlight() }
        link.cancelJobs(of: owner)
    }

    private func localWhenUnavailable() -> (any Transcriber)? {
        if let local = state.withLock({ $0.local }) { return local }
        return link.isUnavailable ? useLocal() : nil
    }

    private func useLocal() -> any Transcriber {
        let made = makeLocal()
        return state.withLock { state in
            if let local = state.local { return local }
            state.local = made
            state.loaded = nil
            return made
        }
    }

    /// How much of `preparingAudio` the app's copy of the audio counts for; the engine's own preparing fills the rest.
    static let copyShare = 0.5

    private static func deliver(_ progress: HelperProgress, to handlers: TranscribeHandlers) {
        switch progress {
        case .partial(let text): handlers.onPartial?(text)
        case .lines(let lines): handlers.onLines?(lines)
        case .progress(let seconds): handlers.onProgress?(seconds)
        case .stage(.preparingAudio): break
        case .stage(let stage): handlers.onStage?(stage)
        case .preparing(let fraction): handlers.onPreparing?(copyShare + fraction * (1 - copyShare))
        case .workProfile(let profile): handlers.onWorkProfile?(profile)
        case .windowEnergies(let energies): handlers.onWindowEnergies?(energies)
        case .text: break
        }
    }
}
