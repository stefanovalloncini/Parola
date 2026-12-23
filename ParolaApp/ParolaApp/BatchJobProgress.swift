import Foundation
import Observation
import ParolaCore

/// One job's bar. Each row observes its own box, so a tick redraws that bar and nothing else.
@MainActor
@Observable
final class BatchJobProgress {
    fileprivate(set) var fraction: Double = 0
    fileprivate(set) var stage: TranscribeStage?
    fileprivate(set) var isDownloading = false

    var check: BatchJobCheck? {
        if isDownloading { return .download }
        return switch stage {
        case .checkingSignOffs: .signOffs
        case .checkingLanguages: .languages
        case .mixingTracks: .mixing
        default: nil
        }
    }
}

/// Per-job progress, kept out of `batchJobs` so a tick never touches the list the pages and menus read.
@MainActor
final class BatchProgressBoard {
    private var boxes: [BatchJob.ID: BatchJobProgress] = [:]
    private var clocks: [BatchJob.ID: JobClock] = [:]
    var now: () -> Date = { Date() }

    /// When a job started and ended, and the estimate its progress feeds.
    private struct JobClock {
        let startedAt: Date
        var endedAt: Date?
        var eta = ETACalculator.decoding
    }

    /// Made on first read, so a row that draws before the first tick still observes the box the tick lands in.
    func box(for id: BatchJob.ID) -> BatchJobProgress {
        if let box = boxes[id] { return box }
        let box = BatchJobProgress()
        boxes[id] = box
        return box
    }

    func fraction(for id: BatchJob.ID) -> Double {
        box(for: id).fraction
    }

    /// A bar never walks backwards.
    func advance(_ id: BatchJob.ID, to fraction: Double) {
        let box = box(for: id)
        guard fraction > box.fraction else { return }
        box.fraction = fraction
        clocks[id]?.eta.observe(progress: fraction, at: now())
    }

    /// A check after the decode starts its own bar, and its own estimate.
    func enter(_ stage: TranscribeStage, for id: BatchJob.ID) {
        let box = box(for: id)
        guard box.stage != stage else { return }
        box.stage = stage
        if stage == .checkingLanguages || stage == .checkingSignOffs {
            box.fraction = 0
            clocks[id]?.eta = ETACalculator()
        }
    }

    /// A link's job downloads first, on a bar of its own that its transcription starts over.
    func downloadBegan(_ id: BatchJob.ID) {
        let box = box(for: id)
        box.fraction = 0
        box.isDownloading = true
    }

    func downloading(_ id: BatchJob.ID, fraction: Double) {
        let box = box(for: id)
        guard box.isDownloading, fraction > box.fraction else { return }
        box.fraction = fraction
    }

    func downloadEnded(_ id: BatchJob.ID) {
        let box = box(for: id)
        box.isDownloading = false
        box.fraction = 0
    }

    func start(_ id: BatchJob.ID) {
        clocks[id] = JobClock(startedAt: now())
    }

    func end(_ id: BatchJob.ID) {
        clocks[id]?.endedAt = now()
    }

    /// The estimate is the one the transcribing page shows for a single file, read from the fraction done; none while speakers are detected.
    func timing(for id: BatchJob.ID, status: BatchJob.Status) -> BatchJobTiming {
        guard let clock = clocks[id] else { return BatchJobTiming() }
        let at = now()
        switch status {
        case .transcribing:
            let remaining = boxes[id]?.stage == .detectingSpeakers
                ? nil : clock.eta.projectedFinish().map { max(0, $0.timeIntervalSince(at)) }
            return BatchJobTiming(elapsed: at.timeIntervalSince(clock.startedAt), remaining: remaining)
        case .done, .failed:
            return BatchJobTiming(took: clock.endedAt.map { $0.timeIntervalSince(clock.startedAt) })
        case .pending, .cancelled:
            return BatchJobTiming()
        }
    }

    func stage(for id: BatchJob.ID) -> TranscribeStage? {
        boxes[id]?.stage
    }

    func reset(_ id: BatchJob.ID) {
        clocks[id] = nil
        guard let box = boxes[id], box.fraction != 0 || box.stage != nil || box.isDownloading else { return }
        box.fraction = 0
        box.stage = nil
        box.isDownloading = false
    }

    func retain(_ ids: Set<BatchJob.ID>) {
        if clocks.keys.contains(where: { !ids.contains($0) }) { clocks = clocks.filter { ids.contains($0.key) } }
        guard boxes.keys.contains(where: { !ids.contains($0) }) else { return }
        boxes = boxes.filter { ids.contains($0.key) }
    }
}

/// How long a job has run and has left, or how long it took, in seconds.
struct BatchJobTiming: Equatable {
    var elapsed: TimeInterval?
    var remaining: TimeInterval?
    var took: TimeInterval?
}

/// A step before or after the decode with a bar of its own.
enum BatchJobCheck: Sendable {
    case download
    case signOffs
    case languages
    case mixing
}
