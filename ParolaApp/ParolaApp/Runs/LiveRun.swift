import Foundation
import Observation
import ParolaCore

/// The transcript of a run as it comes in. The finished page's own rows draw it, so nothing moves when the run ends.
@MainActor
@Observable
final class LiveRun {
    private(set) var transcript = LiveRun.blank
    /// Moves with every change of `transcript`.
    private(set) var version = 0
    private(set) var wordCount = 0
    /// The file being transcribed; nil for a Transcribe Again, whose entry has a page of its own to go back to.
    private(set) var file: URL?
    /// The person went to the Library while it runs; its row in the sidebar leads back.
    var isAside = false
    /// The window's generation when the person came back to the run, which then lands in front of them again.
    @ObservationIgnored var returnedAt: Int?

    @ObservationIgnored private var pacer = LinePacer()
    @ObservationIgnored private var nextID = 0
    @ObservationIgnored private var revealing: Task<Void, Never>?
    @ObservationIgnored private let started = ContinuousClock.now

    private static let blank = Transcript(segments: [], language: "", modelName: "")

    /// Often enough to read as a flow, seldom enough that the rows are laid out a few times a second.
    private static let tick: Duration = .milliseconds(250)

    func begin(_ file: URL) {
        clear()
        self.file = file
    }

    func end() {
        clear()
        file = nil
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
        wordCount = 0
        guard !transcript.segments.isEmpty else { return }
        transcript = Self.blank
        version += 1
    }

    private var now: Double { (ContinuousClock.now - started) / .seconds(1) }

    private func show(_ lines: [LiveLine]) {
        guard !lines.isEmpty else { return }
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
    }
}

extension AppModel {
    /// What the run's row in the sidebar is called; nil with no run to go back to. A take's run has its Recording row.
    var runRowName: String? {
        if case .fetchingLink(let title, _, _) = phase { return title ?? String(localized: "Link") }
        guard let file = liveRun.file else { return nil }
        if let linkRunTitle, linkRunTitle.file == file { return linkRunTitle.title }
        return file.deletingPathExtension().lastPathComponent
    }

    /// Leaves a running file or link to finish on its own while the Library takes the page.
    func setRunAside() {
        guard runIsOnScreen, runRowName != nil else { return }
        liveRun.isAside = true
    }

    /// Back to the run's page, over whatever is open, and it ends in front of the person again.
    func showRun() {
        guard runRowName != nil, !runIsOnScreen else { return }
        clearSearch()
        if transcript != nil { closeTranscript() }
        if let file = liveRun.file {
            sourceFileURL = file
            installPlayer(for: file)
            if !phase.isRun { phase = .transcribing(file: file) }
        }
        liveRun.isAside = false
        liveRun.returnedAt = loadEntryGeneration
        route = .transcript
    }
}
