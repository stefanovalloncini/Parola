import Foundation
import Observation
import ParolaCore

/// A run on its way to its text: what it is, how far it got, and its transcript as it comes in, which the finished page's own
/// rows draw, so nothing moves when it ends. It keeps its own record: another entry can be open over it.
@MainActor
@Observable
final class LiveRun {
    private(set) var transcript = LiveRun.blank
    /// Moves with every change of `transcript`.
    private(set) var version = 0
    private(set) var wordCount = 0
    /// The engine's newest stretch of text, which the bridge reports.
    var partial = ""
    /// The file being transcribed; nil for a Transcribe Again, whose entry has a page of its own to go back to.
    private(set) var file: URL?
    /// The run's step, which `AppModel.phase` stops showing once an entry is opened over it.
    var phase: AppModel.Phase?
    /// The length of `file`; the player's belongs to whatever is open.
    var seconds: Double?
    /// The person went to the Library while it runs; its row in the sidebar leads back.
    var isAside = false
    /// The window's generation when the person came back to the run, which then lands in front of them again.
    @ObservationIgnored var returnedAt: Int?

    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var pacer = LinePacer()
    @ObservationIgnored private var nextID = 0
    /// The lines of the last moments, by the first id of each batch.
    @ObservationIgnored private var batches: [(first: Int, at: Double)] = []
    @ObservationIgnored private var revealing: Task<Void, Never>?
    @ObservationIgnored private let started = ContinuousClock.now

    private static let blank = Transcript(segments: [], language: "", modelName: "")

    /// Often enough to read as a flow, seldom enough that the rows are laid out twice a second.
    private static let tick: Duration = .milliseconds(500)
    /// Long enough for a long transcript's rows to be worked out off the main thread.
    private static let freshSeconds = 1.0

    func begin(_ file: URL) {
        clear()
        self.file = file
    }

    func end() {
        clear()
        file = nil
        phase = nil
        seconds = nil
        isAside = false
        returnedAt = nil
    }

    func add(_ lines: [LiveLine]) {
        pacer.arrived(lines, at: now)
        guard revealing == nil else { return }
        revealing = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.tick)
                guard let self, !Task.isCancelled else { return }
                self.show(self.pacer.due(at: self.now))
                if self.pacer.isEmpty { break }
            }
            self?.revealing = nil
        }
    }

    func clear() {
        revealing?.cancel()
        revealing = nil
        pacer = LinePacer()
        nextID = 0
        batches = []
        wordCount = 0
        if !partial.isEmpty { partial = "" }
        guard !transcript.segments.isEmpty else { return }
        transcript = Self.blank
        version += 1
        onChange?()
    }

    private var now: Double { (ContinuousClock.now - started) / .seconds(1) }

    /// The line has just come in. Rows read it as they are made, so it isn't observed.
    func isFresh(_ id: TranscriptSegment.ID) -> Bool {
        batches.first { now - $0.at < Self.freshSeconds }.map { id >= $0.first } ?? false
    }

    private func show(_ lines: [LiveLine]) {
        guard !lines.isEmpty else { return }
        batches = batches.filter { now - $0.at < Self.freshSeconds } + [(nextID, now)]
        var segments = transcript.segments
        for line in lines {
            let index = segments.partitionIndex { $0.start > line.start }
            // Each line lasts until the next: a gap here is a window still being decoded, not a pause.
            let end = index < segments.count ? segments[index].start : line.start + 1
            segments.insert(TranscriptSegment(id: nextID, start: line.start, end: end, text: line.text), at: index)
            if index > 0 { segments[index - 1].end = line.start }
            nextID += 1
            wordCount += line.text.split(whereSeparator: \.isWhitespace).count
        }
        transcript.segments = segments
        version += 1
        onChange?()
    }
}
