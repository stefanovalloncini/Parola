import Foundation
import ParolaCore

/// Each shown entry's loudness: read from its bundle or measured once at utility priority, however many windows
/// ask, and the measuring stops when no window waits for it any more. Media that could not be measured is not
/// tried again this session until the file changes.
@MainActor
final class EntryLoudness {
    typealias Measure = @Sendable (_ bundle: URL, _ media: URL) async -> LoudnessSidecar.Measured?
    typealias Stamp = @Sendable (_ media: URL) async -> LoudnessSidecar.Source?

    private struct Run {
        let id: Int
        let source: LoudnessSidecar.Source?
        let task: Task<LoudnessSidecar.Measured?, Never>
        var waiters: Set<Int>
    }

    private let measure: Measure
    private let stamp: Stamp
    private var runs: [URL: Run] = [:]
    private var memory: [URL: LoudnessSidecar.Measured] = [:]
    private var memoryOrder: [URL] = []
    private var failed: [URL: LoudnessSidecar.Source] = [:]
    private var nextID = 0
    static let memoryLimit = 12

    init(
        measure: @escaping Measure = { await LoudnessSidecar.loadOrMeasure(bundle: $0, media: $1) },
        stamp: @escaping Stamp = { media in
            let read = await BoundedFileRead.run(deadline: FileReadDeadline.header) { LoudnessSidecar.Source(media: media) }
            guard case .done(let source) = read else { return nil }
            return source
        }
    ) {
        self.measure = measure
        self.stamp = stamp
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

    /// The peaks in memory when the file under them has not changed since.
    func cached(for media: URL) async -> LoudnessPeaks? {
        guard memory[media] != nil else { return nil }
        let source = await stamp(media)
        guard let hit = memory[media] else { return nil }
        guard source == hit.source else {
            forget(media)
            return nil
        }
        return hit.peaks
    }

    func peaks(for media: URL) async -> LoudnessPeaks? {
        guard let bundle = Self.bundle(of: media) else { return nil }
        if let hit = await cached(for: media) { return hit }
        if runs[media] == nil, let gaveUp = failed[media] {
            let source = await stamp(media)
            guard source != gaveUp else { return nil }
            failed[media] = nil
        }
        guard !Task.isCancelled else { return nil }
        nextID += 1
        let waiter = nextID
        let run: Run
        if var running = runs[media] {
            running.waiters.insert(waiter)
            run = running
        } else {
            nextID += 1
            let source = await stamp(media)
            if var running = runs[media] {
                running.waiters.insert(waiter)
                run = running
            } else {
                run = Run(
                    id: nextID,
                    source: source,
                    task: Task.detached(priority: .utility) { [measure] in await measure(bundle, media) },
                    waiters: [waiter]
                )
            }
        }
        runs[media] = run
        let measured = await withTaskCancellationHandler {
            await run.task.value
        } onCancel: {
            Task { @MainActor [weak self] in self?.leave(media, run: run.id, waiter: waiter) }
        }
        finish(media, run: run, measured: measured)
        return Task.isCancelled ? nil : measured?.peaks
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

    private func finish(_ media: URL, run: Run, measured: LoudnessSidecar.Measured?) {
        guard runs[media]?.id == run.id else { return }
        runs[media] = nil
        guard let measured else {
            if let source = run.source { failed[media] = source }
            return
        }
        if memory[media] == nil { memoryOrder.append(media) }
        memory[media] = measured
        while memoryOrder.count > Self.memoryLimit {
            memory[memoryOrder.removeFirst()] = nil
        }
    }

    private func forget(_ media: URL) {
        memory[media] = nil
        memoryOrder.removeAll { $0 == media }
    }
}
