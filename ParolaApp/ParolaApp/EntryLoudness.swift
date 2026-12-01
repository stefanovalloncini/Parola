import Foundation
import ParolaCore

/// Each shown entry's loudness: read from its bundle or measured once at utility priority, however many windows
/// ask, and the measuring stops when no window waits for it any more.
@MainActor
final class EntryLoudness {
    typealias Measure = @Sendable (_ bundle: URL, _ media: URL) async -> LoudnessPeaks?

    private struct Run {
        let id: Int
        let task: Task<LoudnessPeaks?, Never>
        var waiters: Set<Int>
    }

    private let measure: Measure
    private var runs: [URL: Run] = [:]
    private var memory: [URL: (source: LoudnessSidecar.Source, peaks: LoudnessPeaks)] = [:]
    private var memoryOrder: [URL] = []
    private var nextID = 0
    static let memoryLimit = 12

    init(measure: @escaping Measure = { await LoudnessSidecar.loadOrMeasure(bundle: $0, media: $1) }) {
        self.measure = measure
    }

    /// Only an entry's own media has peaks: a file inside a `.parola` bundle.
    nonisolated static func bundle(of media: URL?) -> URL? {
        guard let folder = media?.deletingLastPathComponent(), folder.pathExtension == "parola" else { return nil }
        return folder
    }

    /// The peaks last worked out for this media, unchecked against the file: cheap enough for a view's body.
    func shown(for media: URL) -> LoudnessPeaks? {
        memory[media]?.peaks
    }

    func cached(for media: URL) -> LoudnessPeaks? {
        guard let hit = memory[media] else { return nil }
        guard LoudnessSidecar.Source(media: media) == hit.source else {
            memory[media] = nil
            memoryOrder.removeAll { $0 == media }
            return nil
        }
        return hit.peaks
    }

    func peaks(for media: URL) async -> LoudnessPeaks? {
        guard let bundle = Self.bundle(of: media) else { return nil }
        if let hit = cached(for: media) { return hit }
        nextID += 1
        let waiter = nextID
        let run: Run
        if var running = runs[media] {
            running.waiters.insert(waiter)
            run = running
        } else {
            nextID += 1
            run = Run(
                id: nextID,
                task: Task.detached(priority: .utility) { [measure] in await measure(bundle, media) },
                waiters: [waiter]
            )
        }
        runs[media] = run
        let peaks = await withTaskCancellationHandler {
            await run.task.value
        } onCancel: {
            Task { @MainActor [weak self] in self?.leave(media, run: run.id, waiter: waiter) }
        }
        finish(media, run: run.id, peaks: peaks)
        return Task.isCancelled ? nil : peaks
    }

    private func leave(_ media: URL, run id: Int, waiter: Int) {
        guard var run = runs[media], run.id == id else { return }
        run.waiters.remove(waiter)
        if run.waiters.isEmpty {
            run.task.cancel()
            runs[media] = nil
        } else {
            runs[media] = run
        }
    }

    private func finish(_ media: URL, run id: Int, peaks: LoudnessPeaks?) {
        if runs[media]?.id == id { runs[media] = nil }
        guard let peaks, let source = LoudnessSidecar.Source(media: media) else { return }
        if memory[media] == nil { memoryOrder.append(media) }
        memory[media] = (source, peaks)
        while memoryOrder.count > Self.memoryLimit {
            memory[memoryOrder.removeFirst()] = nil
        }
    }
}
