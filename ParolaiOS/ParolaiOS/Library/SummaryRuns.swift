import Foundation
import Observation
import ParolaCore

/// The summaries being written, one for each transcript at most. A run goes on when its page closes and lands in the library.
@MainActor
@Observable
final class SummaryRuns {
    private var running: [LibraryEntry.ID: Task<Summary, any Error>] = [:]
    /// Why the last run of a transcript gave nothing, until the next one starts.
    private(set) var failures: [LibraryEntry.ID: String] = [:]
    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored var write: @Sendable (Transcript, SummaryOptions) async throws -> Summary = {
        try await SummaryService(budget: .onDevice).summarise($0, options: $1)
    }

    init(library: LibraryStore) {
        self.library = library
    }

    func isWriting(_ id: LibraryEntry.ID) -> Bool { running[id] != nil }

    /// A transcript whose summary is being written gets that run, not a second one.
    @discardableResult
    func start(for id: LibraryEntry.ID) -> Task<Summary, any Error> {
        if let task = running[id] { return task }
        failures[id] = nil
        let task = Task { [library, write] in
            let time = BackgroundTime(named: "Summary")
            defer { time.end() }
            do {
                let written = try await Self.written(for: id, in: library, by: write)
                if !Task.isCancelled { running[id] = nil }
                return written
            } catch {
                // Stop has let go of this run already, and another may be going.
                if !Task.isCancelled {
                    running[id] = nil
                    failures[id] = FailureText.cardMessage(for: error)
                }
                throw error
            }
        }
        running[id] = task
        return task
    }

    /// Leaves the transcript as it was, with the summary it had.
    func stop(_ id: LibraryEntry.ID) {
        running.removeValue(forKey: id)?.cancel()
    }

    func forgetFailure(of id: LibraryEntry.ID) {
        failures[id] = nil
    }

    /// What a long chat is condensed around: the summary the transcript has, the one being written, or a new one, which it keeps.
    func digest(for id: LibraryEntry.ID) async throws -> Summary {
        if let kept = try await library.load(id).document.transcript.summary, !kept.text.isEmpty { return kept }
        return try await start(for: id).value
    }

    /// Written from what the library holds and kept there. When the recording was transcribed again meanwhile, it is written anew from the words there are now.
    private nonisolated static func written(
        for id: LibraryEntry.ID, in library: LibraryStore, by write: @Sendable (Transcript, SummaryOptions) async throws -> Summary
    ) async throws -> Summary {
        while true {
            let loaded = try await library.load(id)
            let asked = loaded.document.transcript
            let summary = try await write(asked, SummaryOptions(style: .automatic).settled(for: asked, recordedAs: loaded.entry.category))
            try Task.checkCancellation()
            guard !summary.isBlank else { throw NoSummary() }
            let kept = try await library.mutateTranscript(for: id) { stored in
                guard !Task.isCancelled, stored.saysTheSame(as: asked) else { return }
                stored.install(summary: summary.renamingOwners(stored.speakerRenames(since: asked)), keepingChapters: true)
            }
            try Task.checkCancellation()
            if kept.saysTheSame(as: asked) { return kept.summary ?? summary }
        }
    }

    private struct NoSummary: LocalizedError {
        var errorDescription: String? { String(localized: "The model didn’t return any text.") }
    }
}

extension Summary {
    var isBlank: Bool { text.allSatisfy(\.isWhitespace) && chapters.isEmpty }
}

private extension Transcript {
    /// The same words at the same times, whoever is said to speak them.
    func saysTheSame(as other: Transcript) -> Bool {
        segments.elementsEqual(other.segments) { $0.text == $1.text && $0.start == $1.start }
    }
}
