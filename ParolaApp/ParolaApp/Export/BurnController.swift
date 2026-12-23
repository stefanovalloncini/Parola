import Foundation
import ParolaCore

/// What burning subtitles reads and calls on the rest of the app, each an existing member of `AppModel`.
@MainActor
protocol BurnHost: AnyObject {
    // MARK: - Open entry
    var transcript: Transcript? { get }
    // MARK: - Runs
    func cancelAndTrack(_ task: inout Task<Void, Never>?)
    func runFinished(_ run: FinishedRun?, hasNotice: Bool)
    func tellOutOfSight(_ run: FinishedRun)
    // MARK: - Export
    func exportSpec(for format: ExportFormat, includeTimestamps: Bool?) -> ExportSpec
}

extension AppModel: BurnHost {}

/// Burns the open transcript into a video as hard subtitles, in a job of its own that runs beside everything else.
@MainActor
@Observable
final class BurnController {
    /// What a test puts in place of the burner and of the sound a burn carries.
    struct StandIns {
        /// Replaces `SubtitleBurner.burn` so burn timing and progress are deterministic; nil burns for real.
        var operation: (@Sendable (Transcript, URL, URL?, URL, SubtitleBurner.Style, @escaping @Sendable (Double) -> Void) async throws -> Void)?
        /// The sound a burn carries for a video Apple players would stop partway; nil keeps the video's own.
        var sound: @Sendable (URL) async -> URL? = { await PlaybackCopies.shared.audio(for: $0) }
    }

    var burnSheetOpen: Bool = false
    /// The burn running beside everything else, or how the last one ended until it is dismissed.
    private(set) var burnJob: BurnJob?
    @ObservationIgnored private var burnTask: Task<Void, Never>?
    @ObservationIgnored private weak var host: (any BurnHost)?

    private let settings: UserSettings
    private let filePicker: FilePicker
    private let standIns: StandIns

    init(settings: UserSettings, filePicker: FilePicker, standIns: StandIns = StandIns()) {
        self.settings = settings
        self.filePicker = filePicker
        self.standIns = standIns
    }

    static func make(for bootstrap: AppBootstrap, settings: UserSettings) -> BurnController {
        BurnController(settings: settings, filePicker: bootstrap.filePicker, standIns: bootstrap.burnStandIns ?? StandIns())
    }

    func connect(to host: any BurnHost) {
        precondition(self.host == nil, "burning connects to its host once")
        self.host = host
    }

    var burnIsRunning: Bool { burnJob?.isRunning == true }

    var burnInFlight: Bool { burnTask != nil }

    func requestBurnSubtitles() {
        guard let host else { return }
        guard host.transcript != nil, burnTask == nil else { return }
        burnSheetOpen = true
    }

    /// Burns the open transcript as it is now: opening another entry or starting a run leaves it going.
    @discardableResult
    func burnSubtitlesIntoVideo() -> Task<Void, Never>? {
        guard let host else { return nil }
        guard let transcript = host.transcript, burnTask == nil else { return nil }
        let style = SubtitleBurner.Style.make(fontSize: settings.burnFontSize, textColor: settings.burnTextColor, outline: settings.burnOutline)
        let options = host.exportSpec(for: .srt, includeTimestamps: nil).options
        let burn = standIns.operation ?? { transcript, video, sound, output, style, progress in
            try await SubtitleBurner.burn(
                transcript: transcript, video: video, sound: sound, to: output, style: style, options: options, progress: progress
            )
        }
        let task = Task { [weak self] in
            guard let self else { return }
            let inputURLs = await self.filePicker.chooseInputFiles(
                allowedTypes: [.movie, .mpeg4Movie, .quickTimeMovie],
                allowsMultiple: false,
                message: "Pick the video to burn subtitles into."
            )
            guard let videoURL = inputURLs.first else { self.burnTask = nil; return }
            let suggested = videoURL.deletingPathExtension().lastPathComponent + " (captioned).mp4"
            guard let outputURL = await self.filePicker.chooseSaveDestination(
                suggestedName: suggested,
                allowedTypes: [.mpeg4Movie]
            ) else { self.burnTask = nil; return }

            let job = BurnJob(id: UUID(), output: outputURL, state: .running(progress: 0))
            self.burnJob = job
            let startedAt = ContinuousClock.now
            do {
                let sound = await self.standIns.sound(videoURL)
                try Task.checkCancellation()
                try await burn(transcript, videoURL, sound, outputURL, style) { [weak self] fraction in
                    Task { @MainActor in self?.updateBurn(job.id, to: .running(progress: fraction)) }
                }
                self.updateBurn(job.id, to: .finished)
                self.host?.runFinished(.video(name: outputURL.lastPathComponent, failure: nil), hasNotice: false)
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: outputURL)
                if self.burnJob?.id == job.id { self.burnJob = nil }
            } catch {
                ParolaLog.error(
                    .export, "burn failed",
                    [.elapsed: .duration(startedAt.duration(to: .now)), .error: .error(error)]
                )
                self.updateBurn(job.id, to: .failed(message: Self.burnFailureMessage(for: error)))
                self.host?.tellOutOfSight(.video(name: outputURL.lastPathComponent, failure: FailureText.message(for: error)))
            }
            if !Task.isCancelled { self.burnTask = nil }
        }
        burnTask = task
        return task
    }

    /// A progress report that arrives after its burn ended must not bring it back.
    private func updateBurn(_ id: BurnJob.ID, to state: BurnJob.State) {
        guard burnJob?.id == id else { return }
        if case .running = state, burnJob?.isRunning != true { return }
        burnJob?.state = state
    }

    func cancelBurn() {
        guard let host else { return }
        host.cancelAndTrack(&burnTask)
    }

    func abandonBurn() {
        burnTask?.cancel(); burnTask = nil
    }

    static let quitLimit: Duration = .seconds(2)

    /// Ends the burn and waits until its half-written video is gone, so a quit leaves no file that looks finished.
    func endForQuit(clock: any Clock<Duration>) async {
        guard burnIsRunning, let task = burnTask else { return }
        abandonBurn()
        _ = await AsyncTimeout.run(Self.quitLimit, clock: clock) { await task.value }
    }

    func dismissBurnJob() {
        guard !burnIsRunning else { return }
        burnJob = nil
    }

    nonisolated static func burnFailureMessage(for error: Error, bundle: Bundle = .main) -> String {
        String(localized: "Burn failed: \(FailureText.message(for: error, bundle: bundle))", bundle: bundle)
    }
}
