import Foundation
import ParolaCore

/// The AI runs in flight, each owned by the entry that asked and landing there whatever is on screen.
@MainActor
@Observable
final class AIJobRegistry {
    enum Kind: Hashable, Sendable {
        case summary
        case chapters
        case actionItems
        case prompt
    }

    struct Key: Hashable, Sendable {
        var entryID: LibraryEntry.ID?
        let kind: Kind
    }

    private var keys: [UUID: Key] = [:]
    @ObservationIgnored private var runs: [UUID: any Sendable] = [:]
    @ObservationIgnored private var cancels: [UUID: @MainActor () -> Void] = [:]
    @ObservationIgnored private var endings: [UUID: @MainActor () -> Void] = [:]

    /// The chat replies on their way, ended and moved with the entry's other runs.
    @ObservationIgnored private(set) lazy var chatReplies = ChatReplies(jobs: self)

    /// Entries a trim or a restore is swapping: a result started now would land on the other content.
    var held: Set<LibraryEntry.ID> = []

    func isRunning(_ kind: Kind, for entryID: LibraryEntry.ID?) -> Bool {
        keys.values.contains(Key(entryID: entryID, kind: kind))
    }

    /// Model work outside the keyed runs: cards, chat replies, and every call of a model `makeLanguageModel(for:)` built.
    @ObservationIgnored private var unkeyed = 0

    /// No AI job of the app's own is running or waiting its turn.
    var isIdle: Bool { keys.isEmpty && unkeyed == 0 }

    func begin() {
        unkeyed += 1
    }

    func end() {
        unkeyed = max(0, unkeyed - 1)
    }

    /// The same model, with each of its calls counted here while it runs.
    nonisolated func counted(_ model: any LanguageModel) -> any LanguageModel {
        CountedLanguageModel(base: model, registry: self)
    }

    /// Runs `work` unless the kind already runs for the entry; `land`/`fail` get the owner at the end, a cancelled run neither. `ended` hears of every end.
    @discardableResult
    func start<Output: Sendable>(
        _ kind: Kind,
        for entryID: LibraryEntry.ID?,
        work: @escaping @Sendable () async throws -> Output,
        land: @escaping @MainActor (Output, LibraryEntry.ID?) async -> Void,
        fail: @escaping @MainActor (any Error, LibraryEntry.ID?) -> Void,
        ended: (@MainActor () -> Void)? = nil
    ) -> Task<Output, any Error>? {
        guard !isRunning(kind, for: entryID) else { return nil }
        if let entryID, held.contains(entryID) {
            fail(TrimNotDone(reason: AppModel.trimBusyNote()), entryID)
            return nil
        }
        let id = UUID()
        let run = Task { try await work() }
        keys[id] = Key(entryID: entryID, kind: kind)
        runs[id] = run
        cancels[id] = { run.cancel() }
        endings[id] = ended
        Task { [weak self] in
            let outcome = await run.result
            guard let self, let owner = self.keys[id] else { return }
            switch outcome {
            case .success(let output):
                await land(output, owner.entryID)
            case .failure(let error):
                if !(error is CancellationError) { fail(error, owner.entryID) }
            }
            self.finish(id)
        }
        return run
    }

    /// The run of `kind` in flight for the entry, to wait on instead of starting another.
    func running<Output: Sendable>(_ kind: Kind, for entryID: LibraryEntry.ID?, as output: Output.Type) -> Task<Output, any Error>? {
        let key = Key(entryID: entryID, kind: kind)
        guard let id = keys.first(where: { $0.value == key })?.key else { return nil }
        return runs[id] as? Task<Output, any Error>
    }

    func cancel(_ kind: Kind, for entryID: LibraryEntry.ID?) {
        let key = Key(entryID: entryID, kind: kind)
        for (id, owner) in keys where owner == key { drop(id) }
    }

    /// The entry was trashed or its transcript replaced, so nothing still running for it may land.
    func cancelAll(for entryID: LibraryEntry.ID, isDeleted: Bool = false) {
        for (id, owner) in keys where owner.entryID == entryID { drop(id) }
        chatReplies.cancelAll(for: entryID, isDeleted: isDeleted)
    }

    /// Runs asked for before their transcript was saved now belong to the entry it was saved as.
    func adoptUnsaved(as entryID: LibraryEntry.ID) {
        for (id, owner) in keys where owner.entryID == nil { keys[id]?.entryID = entryID }
        chatReplies.adoptUnsaved(as: entryID)
    }

    /// An unsaved transcript left the screen for good, so its runs have nowhere to land.
    func cancelUnsaved() {
        for (id, owner) in keys where owner.entryID == nil { drop(id) }
        chatReplies.cancelUnsaved()
    }

    private func drop(_ id: UUID) {
        cancels.removeValue(forKey: id)?()
        finish(id)
    }

    private func finish(_ id: UUID) {
        keys[id] = nil
        runs[id] = nil
        cancels[id] = nil
        endings.removeValue(forKey: id)?()
    }
}

/// A model whose calls the registry counts, so a job that gives way to the app's other AI work sees them.
private struct CountedLanguageModel: LanguageModel {
    let base: any LanguageModel
    let registry: AIJobRegistry

    func respond(history: [ChatTurn]) async throws -> String {
        await registry.begin()
        do {
            let reply = try await base.respond(history: history)
            await registry.end()
            return reply
        } catch {
            await registry.end()
            throw error
        }
    }

    func stream(history: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        let base = base
        let registry = registry
        return AsyncThrowingStream { continuation in
            let task = Task {
                await registry.begin()
                do {
                    for try await chunk in base.stream(history: history) { continuation.yield(chunk) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
                await registry.end()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
