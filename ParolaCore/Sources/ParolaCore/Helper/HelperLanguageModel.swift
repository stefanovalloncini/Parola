import Foundation
import os

/// Loads the downloaded language model in the helper process, and in the app through `local` when no helper can start.
public struct HelperModelEngine: LocalModelEngine {
    private let link: EngineHelperLink
    private let local: any LocalModelEngine

    public init(link: EngineHelperLink, local: any LocalModelEngine) {
        self.link = link
        self.local = local
    }

    public func load(_ model: LocalLanguageModel, from file: URL) throws -> any LocalModelSession {
        if link.isUnavailable { return try local.load(model, from: file) }
        let session = HelperModelSession(model: model, file: file, link: link, local: local)
        do {
            try session.wait(for: .loadLanguageModel(owner: session.owner, model: model.id, file: file))
        } catch is HelperUnavailable {
            return try local.load(model, from: file)
        }
        return session
    }
}

/// The model as the helper holds it. Its calls block the runner's own thread, as the model's calls in the app do.
final class HelperModelSession: LocalModelSession {
    let owner: Int
    private let model: LocalLanguageModel
    private let file: URL
    private let link: EngineHelperLink
    private let local: any LocalModelEngine
    private var localSession: (any LocalModelSession)?

    init(model: LocalLanguageModel, file: URL, link: EngineHelperLink, local: any LocalModelEngine) {
        self.model = model
        self.file = file
        self.link = link
        self.local = local
        self.owner = link.newOwner()
    }

    deinit {
        link.release(owner)
    }

    func generate(
        _ prompt: LocalPrompt,
        maxTokens: Int,
        sampling: LocalLanguageModel.Sampling,
        shouldStop: () -> Bool,
        emit: (String) -> Void
    ) throws {
        if let localSession {
            return try localSession.generate(prompt, maxTokens: maxTokens, sampling: sampling, shouldStop: shouldStop, emit: emit)
        }
        let work = HelperWork.generate(
            owner: owner, model: model.id, file: file, prompt: prompt, maxTokens: maxTokens, sampling: sampling
        )
        do {
            try wait(for: work, shouldStop: shouldStop, emit: emit)
        } catch is HelperUnavailable {
            let session = try local.load(model, from: file)
            localSession = session
            try session.generate(prompt, maxTokens: maxTokens, sampling: sampling, shouldStop: shouldStop, emit: emit)
        }
    }

    private struct Inbox {
        var pieces: [String] = []
        var result: Result<Void, any Error>?
    }

    /// Blocks until the helper ends `work`, handing over each piece of text as it comes and cancelling once `shouldStop` says so.
    func wait(for work: HelperWork, shouldStop: () -> Bool = { false }, emit: (String) -> Void = { _ in }) throws {
        let inbox = OSAllocatedUnfairLock(initialState: Inbox())
        let arrived = DispatchSemaphore(value: 0)
        let link = link
        let task = Task {
            let result: Result<Void, any Error>
            do {
                _ = try await link.run(work) { progress in
                    guard case .text(let piece) = progress else { return }
                    inbox.withLock { $0.pieces.append(piece) }
                    arrived.signal()
                }
                result = .success(())
            } catch is HelperStopped {
                result = .failure(EngineHelperError.languageModelStopped)
            } catch {
                result = .failure(error)
            }
            inbox.withLock { $0.result = result }
            arrived.signal()
        }
        var stopping = false
        while true {
            _ = arrived.wait(timeout: .now() + .milliseconds(50))
            let (pieces, result) = inbox.withLock { inbox in
                defer { inbox.pieces = [] }
                return (inbox.pieces, inbox.result)
            }
            for piece in pieces { emit(piece) }
            if let result { return try result.get() }
            if !stopping, shouldStop() {
                stopping = true
                task.cancel()
            }
        }
    }
}
