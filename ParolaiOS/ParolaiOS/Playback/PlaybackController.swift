import Foundation
import SwiftUI
import AVFoundation
import ParolaCore

@MainActor
@Observable
final class PlaybackController {
    private(set) var currentTime: TimeInterval = 0
    private(set) var isPlaying = false
    private(set) var duration: TimeInterval = 0
    private(set) var index: TranscriptIndex?
    private(set) var currentSegmentID: TranscriptSegment.ID?
    private(set) var currentWordID: WordTiming.ID?
    private(set) var rate: Float = 1

    /// Whose page loaded the player last: a page that is gone can still have work landing.
    @ObservationIgnored private(set) var entryID: LibraryEntry.ID?
    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    @ObservationIgnored private var durationTask: Task<Void, Never>?
    @ObservationIgnored private var indexTask: Task<Void, Never>?
    @ObservationIgnored private var hasTicked = false
    @ObservationIgnored private var unindexedSegments: [TranscriptSegment] = []
    @ObservationIgnored private var seekGeneration = 0
    @ObservationIgnored private var pendingSeek: Int?
    @ObservationIgnored private var keptPlace: (url: URL, time: TimeInterval, isPlaying: Bool)?
    @ObservationIgnored var seekHoldLimit: Duration = .milliseconds(750)

    var hasAudio: Bool { player != nil }

    var follow: PlaybackFollow { PlaybackFollow(segmentID: currentSegmentID, isPlaying: isPlaying) }

    func isActive(segment id: TranscriptSegment.ID) -> Bool { currentSegmentID == id }

    /// Reads the word only for the active segment, so a word change invalidates no other row.
    func activeWordID(inSegment id: TranscriptSegment.ID) -> WordTiming.ID? {
        currentSegmentID == id ? currentWordID : nil
    }

    isolated deinit {
        tearDown()
    }

    /// For a page about to be made again by a change of layout: the next load of the same audio goes on from here.
    func keepPlace() {
        guard let url = (player?.currentItem?.asset as? AVURLAsset)?.url else { return }
        keptPlace = (url, currentTime, isPlaying)
    }

    func load(audioURL: URL?, transcript: Transcript, of entryID: LibraryEntry.ID? = nil) {
        let place = keptPlace
        keptPlace = nil
        tearDown()
        self.entryID = entryID
        unindexedSegments = transcript.segments
        indexTask = Task { [weak self] in
            let built = await Task.detached(priority: .userInitiated) { TranscriptIndex(transcript: transcript) }.value
            guard !Task.isCancelled else { return }
            self?.installIndex(built)
        }
        guard let audioURL else { return }

        let item = AVPlayerItem(url: audioURL)
        let player = AVPlayer(playerItem: item)
        player.defaultRate = rate
        self.player = player

        durationTask?.cancel()
        durationTask = Task { [weak self] in
            let seconds = try? await item.asset.load(.duration).seconds
            guard !Task.isCancelled else { return }
            self?.duration = seconds ?? 0
        }

        let interval = CMTime(seconds: 0.1, preferredTimescale: 1000)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                self?.observerTick(time.seconds.isFinite ? time.seconds : 0)
            }
        }
        #if DEBUG
        Self.liveTimeObserverCount += 1
        #endif
        statusObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                // The end, a call or unplugged headphones stop the player on their own; the status is read when this runs, so a Play since then stands.
                guard let self, self.player?.timeControlStatus == .paused, self.isPlaying else { return }
                self.isPlaying = false
            }
        }
        if let place, place.url == audioURL {
            seek(to: place.time)
            if place.isPlaying { play() }
        }
    }

    var isOutputActive: Bool { player.map { $0.timeControlStatus != .paused } ?? false }

    func play() {
        guard let player else { return }
        configurePlaybackSession()
        if duration > 0, currentTime >= duration - 0.05 {
            seekGeneration += 1
            pendingSeek = nil
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            tick(to: 0)
        } else {
            tick(to: currentTime)
        }
        player.play()
        isPlaying = true
    }

    func cancelIndexing() {
        indexTask?.cancel()
        indexTask = nil
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func toggle() {
        guard player != nil else { return }
        isPlaying ? pause() : play()
    }

    func setRate(_ value: Float) {
        rate = value
        player?.defaultRate = value
        if isPlaying { player?.rate = value }
    }

    func skip(by seconds: TimeInterval) {
        let target = currentTime + seconds
        seek(to: duration > 0 ? min(max(target, 0), duration) : max(target, 0))
    }

    func seek(to time: TimeInterval) {
        guard let player else { return }
        let t = CMTime(seconds: max(0, time), preferredTimescale: 1000)
        seekGeneration += 1
        let generation = seekGeneration
        pendingSeek = generation
        tick(to: time)
        let holdLimit = seekHoldLimit
        Task { [weak self] in
            _ = await player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
            self?.seekCompleted(generation: generation, time: time)
        }
        Task { [weak self] in
            try? await Task.sleep(for: holdLimit)
            self?.releaseHold(generation: generation)
        }
    }

    private func configurePlaybackSession() {
        guard !RecordingAudioSession.isHeld else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback)
        try? session.setActive(true)
    }

    private func observerTick(_ time: TimeInterval) {
        guard pendingSeek == nil else { return }
        tick(to: time)
    }

    private func seekCompleted(generation: Int, time: TimeInterval) {
        guard pendingSeek == generation else { return }
        pendingSeek = nil
        tick(to: time)
    }

    private func releaseHold(generation: Int) {
        guard pendingSeek == generation else { return }
        pendingSeek = nil
    }

    private func installIndex(_ built: TranscriptIndex) {
        index = built
        unindexedSegments = []
        if hasTicked { tick(to: currentTime) }
    }

    private func tick(to time: TimeInterval) {
        hasTicked = true
        currentTime = time
        let segID = index?.segmentID(at: time) ?? TranscriptIndex.segmentID(at: time, scanning: unindexedSegments)
        if segID != currentSegmentID { currentSegmentID = segID }
        let wordID = index?.word(at: time)?.id
        if wordID != currentWordID { currentWordID = wordID }
    }

    #if DEBUG
    static var liveTimeObserverCount = 0

    func _indexReadyForTest() async { await indexTask?.value }

    var _indexTaskForTest: Task<Void, Never>? { indexTask }

    func _setCurrentTimeForTest(_ value: TimeInterval) {
        tick(to: value)
    }

    var _latestSeekGenerationForTest: Int { seekGeneration }

    func _completeSeekForTest(generation: Int, time: TimeInterval) {
        seekCompleted(generation: generation, time: time)
    }

    func _simulateObserverTickForTest(_ value: TimeInterval) {
        observerTick(value)
    }

    func _releaseHoldForTest(generation: Int) {
        releaseHold(generation: generation)
    }
    #endif

    private func tearDown() {
        durationTask?.cancel()
        durationTask = nil
        indexTask?.cancel()
        indexTask = nil
        hasTicked = false
        index = nil
        unindexedSegments = []
        pendingSeek = nil
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
            #if DEBUG
            Self.liveTimeObserverCount -= 1
            #endif
        }
        timeObserver = nil
        statusObserver?.invalidate()
        statusObserver = nil
        player?.pause()
        player = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        currentSegmentID = nil
        currentWordID = nil
    }
}

struct PlaybackFollow: Equatable {
    let segmentID: TranscriptSegment.ID?
    let isPlaying: Bool

    /// A new line, or the line already marked when playback starts; nil leaves the list where it is.
    static func scrollTarget(from old: PlaybackFollow, to new: PlaybackFollow) -> TranscriptSegment.ID? {
        guard let id = new.segmentID else { return nil }
        if id != old.segmentID { return id }
        return new.isPlaying && !old.isPlaying ? id : nil
    }
}
