import AVFoundation
import Foundation
import MediaPlayer
import Observation
import ParolaCore
import ParolaSpeech

/// One window's player, clock and selection: the main window's and each viewer's own.
@MainActor
@Observable
final class TranscriptPlayback {
    var player: AVPlayer?
    var currentTime: Double = 0 {
        didSet {
            watchedTime = currentTime
            clockMoved()
        }
    }
    var isPlaying = false {
        didSet {
            guard isPlaying != oldValue else { return }
            if isPlaying { holdsNowPlaying = nowPlaying != nil }
            refreshNowPlaying()
            if isPlaying { onStartedPlaying?() }
        }
    }
    var currentSegmentID: TranscriptSegment.ID? {
        didSet {
            if hasCurrentSegment != (currentSegmentID != nil) { hasCurrentSegment = currentSegmentID != nil }
            noteNextSegment()
            if currentSegmentID != oldValue { onSelectionChanged?() }
        }
    }
    var currentWordID: WordTiming.ID? {
        didSet {
            guard currentWordID != oldValue else { return }
            watchedWordID = currentWordID
            clockMoved()
        }
    }
    var pendingRevealSegmentID: TranscriptSegment.ID?
    private(set) var hasCurrentSegment = false
    /// Whether a segment follows the current one; it flips far less often than the segment moves, so a menu can read it.
    private(set) var currentSegmentHasNext = false
    /// Whether the transcript scrolls after the playhead: a reader's own scroll ends it, and a click, a seek or a Play starts it again.
    private(set) var following = true
    private(set) var rate: Double = 1
    var durationSeconds: Double = 0
    /// The line Play First Line is playing: the player stops at its end, and any other move of the transport lets it play on.
    private(set) var playingLine: TranscriptSegment.ID?

    @ObservationIgnored var segments: [TranscriptSegment] = [] {
        didSet {
            currentSegmentIndex = nil
            dropSelectionOfRemovedSegments()
            noteNextSegment()
            let spans = SpeakerTimeline.spans(of: segments)
            if spans != speakerSpans { speakerSpans = spans }
        }
    }
    /// Who speaks when, worked out once per new set of segments for the band under the scrubber; empty with fewer than two speakers.
    private(set) var speakerSpans: [SpeakerSpan] = []
    @ObservationIgnored var currentSegmentIndex: Int?
    @ObservationIgnored private(set) var installedURL: URL?
    /// Counts installs, so a view can tell new audio under the same URL from the same player.
    @ObservationIgnored private(set) var installs = 0
    @ObservationIgnored var timeObserver: Any?
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    @ObservationIgnored private var clickedSegmentID: TranscriptSegment.ID?
    @ObservationIgnored private var layoutAnchor: (entryID: LibraryEntry.ID?, segmentID: TranscriptSegment.ID)?
    @ObservationIgnored private var layoutSelection: (entryID: LibraryEntry.ID?, segmentIDs: [TranscriptSegment.ID])?
    @ObservationIgnored private var scrubState: Scrub?
    @ObservationIgnored private var copyTask: Task<Void, Never>?
    @ObservationIgnored private var lineEnd: Double?
    @ObservationIgnored private var lineEndObserver: Any?
    /// The copy the player plays in place of the file's own audio, which Apple's decoder gives up on partway.
    @ObservationIgnored private(set) var playingCopy: URL?
    @ObservationIgnored var playableCopy: @Sendable (URL) async -> URL? = { await PlaybackCopies.shared.audio(for: $0) }

    private struct Scrub {
        var resumes: Bool
        var inFlight = false
        var pending: Double?
    }

    /// The row the arrow keys moved to, while its focus ring shows; nil once a click or another focus replaces it.
    @ObservationIgnored var keyFocusedSegmentID: TranscriptSegment.ID? {
        didSet { if hasKeyFocusedSegment != (keyFocusedSegmentID != nil) { hasKeyFocusedSegment = keyFocusedSegmentID != nil } }
    }
    private(set) var hasKeyFocusedSegment = false

    @ObservationIgnored private var clockWatchers: [ObjectIdentifier: @MainActor () -> Void] = [:]
    /// The clock as its watchers read it: unobserved, so a read inside a view's update doesn't make SwiftUI run that update on every tick.
    @ObservationIgnored private(set) var watchedTime: Double = 0
    @ObservationIgnored private(set) var watchedWordID: WordTiming.ID?

    @ObservationIgnored var skipsSilences: @MainActor () -> Bool = { false }
    @ObservationIgnored var onStartedPlaying: (@MainActor () -> Void)?
    @ObservationIgnored var onSelectionChanged: (@MainActor () -> Void)?
    @ObservationIgnored var onRateChanged: (@MainActor (Double) -> Void)?
    @ObservationIgnored private var nowPlaying: (any NowPlayingPublishing)?
    /// True while a take, a dictation or live captions run: the keys may pause the transcript but not start it.
    @ObservationIgnored var refusesRemoteCommands: @MainActor () -> Bool = { false }
    @ObservationIgnored private var nowPlayingTitle: @MainActor () -> String = { "" }
    /// Set by the first play since the player came: a file only loaded leaves the keys to whoever has them.
    @ObservationIgnored private var holdsNowPlaying = false

    // MARK: - The player

    func install(url: URL) {
        tearDown()
        installedURL = url
        installs += 1
        let player = AVPlayer(url: url)
        player.currentItem?.audioTimePitchAlgorithm = .spectral
        player.defaultRate = Float(rate)
        self.player = player
        let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let seconds = CMTimeGetSeconds(time)
            MainActor.assumeIsolated { self?.tick(to: seconds) }
        }
        statusObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                // A scrub holds the player still without the transport flipping to Play, and the status is read when this runs, not when it changed.
                guard let self, self.scrubState == nil else { return }
                let playing = self.player?.timeControlStatus == .playing
                guard self.isPlaying != playing else { return }
                self.isPlaying = playing
            }
        }
        copyTask = Task { [weak self, playableCopy] in
            guard let copy = await playableCopy(url) else { return }
            let asset = await PlaybackCopy.playerAsset(media: url, audio: copy)
            guard let self, !Task.isCancelled, self.installedURL == url else { return }
            self.play(asset, from: copy)
        }
    }

    /// Swaps the sound under the listener: where they were, and whether it was playing, carry over.
    private func play(_ asset: AVAsset, from copy: URL) {
        guard let player else { return }
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .spectral
        let resumes = player.timeControlStatus != .paused
        let position = player.currentTime()
        player.replaceCurrentItem(with: item)
        playingCopy = copy
        if CMTimeGetSeconds(position) > 0 { player.seek(to: position, toleranceBefore: .zero, toleranceAfter: .zero) }
        if resumes { play() }
    }

    func tearDown() {
        forgetLine()
        releaseNowPlaying()
        copyTask?.cancel()
        copyTask = nil
        playingCopy = nil
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        statusObserver?.invalidate()
        statusObserver = nil
        player?.pause()
        player = nil
        scrubState = nil
        installedURL = nil
        isPlaying = false
    }

    /// Back to the start with nothing selected, for a window that is about to load another file.
    func resetPosition() {
        currentTime = 0
        currentSegmentID = nil
        pendingRevealSegmentID = nil
        currentWordID = nil
    }

    /// `moved` runs after every move of the clock or of the spoken word, outside SwiftUI: for what follows the playhead as it draws.
    func watchClock(_ owner: AnyObject, _ moved: @escaping @MainActor () -> Void) {
        clockWatchers[ObjectIdentifier(owner)] = moved
    }

    func unwatchClock(_ owner: AnyObject) {
        clockWatchers[ObjectIdentifier(owner)] = nil
    }

    var clockWatcherCount: Int { clockWatchers.count }

    private func clockMoved() {
        for moved in clockWatchers.values { moved() }
    }

    func tick(to seconds: Double) {
        guard seconds.isFinite, scrubState == nil else { return }
        if let lineEnd, seconds >= lineEnd { stopLine() }
        currentTime = seconds
        updateCurrentSegment(time: seconds)
        maybeSkipSilence(currentTime: seconds)
    }

    // MARK: - Transport

    func togglePlayPause() {
        guard let player else { return }
        forgetLine()
        if player.timeControlStatus == .playing {
            player.pause()
            return
        }
        if Self.playbackIsAtEnd(current: currentTime, duration: durationSeconds) { seek(to: 0, precise: false) }
        resumeFollowing()
        play()
    }

    func pauseIfPlaying() {
        guard player?.timeControlStatus == .playing else { return }
        player?.pause()
    }

    func play() {
        player?.play()
        player?.rate = Float(rate)
    }

    /// Every seek lands here and ends a reveal first; `precise: false` leaves the landing spot to AVPlayer's own tolerance.
    func seek(to seconds: Double, precise: Bool = true) {
        guard seconds.isFinite else { return }
        forgetLine()
        let target = clamped(seconds)
        pendingRevealSegmentID = nil
        currentTime = target
        updateCurrentSegment(time: target)
        refreshNowPlaying()
        guard let player else { return }
        let time = CMTime(seconds: target, preferredTimescale: 600)
        if precise {
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            player.seek(to: time)
        }
    }

    /// A drag on the scrubber: loose seeks, one at a time, and no sound until `finishScrub`.
    func scrub(to seconds: Double) {
        guard let player, seconds.isFinite else { return }
        forgetLine()
        if scrubState == nil {
            scrubState = Scrub(resumes: player.timeControlStatus != .paused)
            player.pause()
            resumeFollowing()
        }
        let target = clamped(seconds)
        pendingRevealSegmentID = nil
        currentTime = target
        updateCurrentSegment(time: target)
        scrubState?.pending = target
        chaseScrub()
    }

    /// The release, or a keyboard step: lands on the exact time and plays on if it was playing.
    func finishScrub(at seconds: Double) {
        let resumes = scrubState?.resumes ?? false
        scrubState = nil
        resumeFollowing()
        seek(to: seconds)
        if resumes { play() }
    }

    private func chaseScrub() {
        guard let player, var state = scrubState, !state.inFlight, let target = state.pending else { return }
        state.pending = nil
        state.inFlight = true
        scrubState = state
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: .positiveInfinity,
            toleranceAfter: .positiveInfinity
        ) { [weak self] _ in
            Task { @MainActor in
                self?.scrubState?.inFlight = false
                self?.chaseScrub()
            }
        }
    }

    private func clamped(_ seconds: Double) -> Double {
        let target = max(0, seconds)
        return durationSeconds > 0 ? min(target, durationSeconds) : target
    }

    func seekAndPlay(seconds: Double) {
        guard player != nil, seconds.isFinite else { return }
        resumeFollowing()
        seek(to: seconds)
        play()
    }

    /// A jump to a flag or a chapter from the keys: lands there and keeps playing or paused as it was.
    func jump(toSeconds seconds: Double) {
        resumeFollowing()
        seek(to: seconds)
    }

    func skip(by seconds: Double) {
        resumeFollowing()
        seek(to: Self.skipTarget(current: playerTime, by: seconds))
    }

    /// The player's own clock, finer than `currentTime`, which moves in ticks.
    var playerTime: Double {
        guard let player else { return currentTime }
        let seconds = CMTimeGetSeconds(player.currentTime())
        return seconds.isFinite ? seconds : currentTime
    }

    /// Play from Here: a click on this segment's row.
    func play(from segment: TranscriptSegment) {
        guard player != nil else { return }
        noteClick(on: segment.id)
        jump(to: segment)
    }

    /// A click on a segment plays from it when there is audio; without it, the click still chooses the segment and moves the clock to its start.
    func choose(_ segment: TranscriptSegment) {
        if player != nil {
            play(from: segment)
            return
        }
        noteClick(on: segment.id)
        resumeFollowing()
        currentSegmentID = segment.id
        seek(to: segment.start)
    }

    func noteLayoutAnchor(_ segmentID: TranscriptSegment.ID?, in entryID: LibraryEntry.ID?) {
        layoutAnchor = segmentID.map { (entryID, $0) }
    }

    /// The first segment in view when the other layout went away, once, for the same entry.
    func takeLayoutAnchor(in entryID: LibraryEntry.ID?) -> TranscriptSegment.ID? {
        defer { layoutAnchor = nil }
        guard let layoutAnchor, layoutAnchor.entryID == entryID else { return nil }
        return layoutAnchor.segmentID
    }

    func noteLayoutSelection(_ segmentIDs: [TranscriptSegment.ID], in entryID: LibraryEntry.ID?) {
        layoutSelection = segmentIDs.isEmpty ? nil : (entryID, segmentIDs)
    }

    /// The segments picked or selected when the other layout went away, once, for the same entry.
    func takeLayoutSelection(in entryID: LibraryEntry.ID?) -> [TranscriptSegment.ID] {
        defer { layoutSelection = nil }
        guard let layoutSelection, layoutSelection.entryID == entryID else { return [] }
        return layoutSelection.segmentIDs
    }

    func chooseSegment(id: TranscriptSegment.ID) {
        guard let segment = segments.first(where: { $0.id == id }) else { return }
        choose(segment)
    }

    /// Next or previous from the playing segment; past either end, or with none playing, it starts from the first.
    func step(forward: Bool) {
        guard player != nil, let first = segments.first else { return }
        guard let current = currentSegmentID, let index = segments.firstIndex(where: { $0.id == current }) else {
            jump(to: first)
            return
        }
        let target = index + (forward ? 1 : -1)
        jump(to: segments.indices.contains(target) ? segments[target] : first)
    }

    private func jump(to segment: TranscriptSegment) {
        resumeFollowing()
        seek(to: segment.start)
        play()
    }

    /// Plays one line and stops at its end: a speaker's first line, heard from the People list.
    func playLine(_ segment: TranscriptSegment) {
        guard let player else { return }
        jump(to: segment)
        playingLine = segment.id
        lineEnd = segment.end
        let end = NSValue(time: CMTime(seconds: segment.end, preferredTimescale: 600))
        lineEndObserver = player.addBoundaryTimeObserver(forTimes: [end], queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.stopLine() }
        }
    }

    /// Pauses a line Play First Line started; anything else playing is left alone.
    func stopLine() {
        guard playingLine != nil else { return }
        player?.pause()
        forgetLine()
    }

    private func forgetLine() {
        if let lineEndObserver, let player { player.removeTimeObserver(lineEndObserver) }
        lineEndObserver = nil
        lineEnd = nil
        if playingLine != nil { playingLine = nil }
    }

    // MARK: - Speed

    /// A speed the user picked: it reaches the player now and the next play, and the owner hears of it.
    func setRate(_ value: Double) {
        rate = value
        applyRate()
        refreshNowPlaying()
        onRateChanged?(value)
    }

    func stepRate(faster: Bool) {
        guard let next = PlaybackSpeed.step(from: rate, faster: faster) else { return }
        setRate(next)
    }

    /// The owner's own speed setting changed under the window; nothing is reported back.
    func adoptRate(_ value: Double) {
        guard value != rate else { return }
        rate = value
        applyRate()
        refreshNowPlaying()
    }

    private func applyRate() {
        guard let player else { return }
        player.defaultRate = Float(rate)
        if player.timeControlStatus == .playing { player.rate = Float(rate) }
    }

    // MARK: - Now Playing and the media keys

    /// The keyboard's play and skip keys, headphone buttons and Now Playing reach this player through `nowPlaying` once it plays.
    func publishNowPlaying(to nowPlaying: any NowPlayingPublishing, title: @escaping @MainActor () -> String) {
        self.nowPlaying = nowPlaying
        nowPlayingTitle = title
        nowPlaying.onCommand = { [weak self] command in
            self?.handle(command) ?? .noActionableNowPlayingItem
        }
    }

    private func refreshNowPlaying() {
        guard holdsNowPlaying, let nowPlaying else { return }
        let clock = NowPlayingClock(elapsed: currentTime, duration: durationSeconds, rate: isPlaying ? rate : 0)
        nowPlaying.publish(title: nowPlayingTitle(), clock: clock, isPlaying: isPlaying)
    }

    private func releaseNowPlaying() {
        guard holdsNowPlaying else { return }
        holdsNowPlaying = false
        nowPlaying?.withdraw()
    }

    private func handle(_ command: NowPlayingCommand) -> MPRemoteCommandHandlerStatus {
        guard holdsNowPlaying else { return .noActionableNowPlayingItem }
        let pauses = command == .pause || (command == .toggle && isPlaying)
        if !pauses, refusesRemoteCommands() { return .commandFailed }
        switch command {
        case .play: if !isPlaying { togglePlayPause() }
        case .pause: pauseIfPlaying()
        case .toggle: togglePlayPause()
        case .next: skip(by: PlaybackSkip.forward.seconds)
        case .previous: skip(by: PlaybackSkip.back.seconds)
        }
        return .success
    }

    // MARK: - The selection

    func updateCurrentSegment(time: Double) {
        guard !segments.isEmpty else { return }
        // A reveal owns the selection until playback starts: the player's first tick covers t = 0 and would drag it back to the top.
        if pendingRevealSegmentID != nil {
            guard player?.timeControlStatus == .playing else { return }
            pendingRevealSegmentID = nil
        }
        let matchIndex = cachedOrSearchedIndex(coveringTime: time)
        currentSegmentIndex = matchIndex
        let match = matchIndex.map { segments[$0] }
        if currentSegmentID != match?.id {
            currentSegmentID = match?.id
        }
        let newWordID = match?.word(at: time)?.id
        if currentWordID != newWordID {
            currentWordID = newWordID
        }
    }

    /// A split, a merge or their undo retires ids, and a paused clock never ticks to move the selection off one.
    private func dropSelectionOfRemovedSegments() {
        if let focused = keyFocusedSegmentID, !segments.contains(where: { $0.id == focused }) {
            keyFocusedSegmentID = nil
        }
        guard let current = currentSegmentID, !segments.contains(where: { $0.id == current }) else { return }
        // The last to start, so a clock parked on a shared boundary keeps the later segment a click chose.
        let match = segments.last { $0.start <= currentTime && currentTime <= $0.end }
        currentSegmentID = match?.id
        currentWordID = match?.word(at: currentTime)?.id
    }

    private func noteNextSegment() {
        let hasNext = currentSegmentID != nil && segments.last.map { $0.id != currentSegmentID } == true
        if currentSegmentHasNext != hasNext { currentSegmentHasNext = hasNext }
    }

    private func cachedOrSearchedIndex(coveringTime time: Double) -> Int? {
        if let idx = currentSegmentIndex,
           segments.indices.contains(idx),
           segments[idx].id == currentSegmentID,
           time >= segments[idx].start, time <= segments[idx].end {
            return idx
        }
        // A selection set from outside (Find, a deep link) has no cached index yet; honour it once, then the fast path takes over.
        if let cached = currentSegmentID,
           let idx = segments.firstIndex(where: { $0.id == cached }),
           time >= segments[idx].start, time <= segments[idx].end {
            return idx
        }
        return segments.binarySearchSegmentIndex(coveringTime: time)
    }

    func maybeSkipSilence(currentTime: Double) {
        guard skipsSilences(),
              let player,
              player.timeControlStatus == .playing,
              let target = Self.silenceSkipTarget(at: currentTime, in: segments, duration: durationSeconds) else {
            return
        }
        seek(to: target)
    }

    // MARK: - Following

    /// A clicked row is already under the pointer; scrolling it to the centre would put the second click of a double click on another row.
    func shouldScrollToCurrentSegment(_ id: TranscriptSegment.ID) -> Bool {
        defer { clickedSegmentID = nil }
        return id != clickedSegmentID
    }

    enum SelectionScroll {
        case none
        /// A search result or a Find step: the row comes to the middle at once.
        case reveal
        /// The audio moved on: the follow decides whether the view needs to move.
        case follow
    }

    /// What a move of the selection asks of the scroll, never anything for the row the user just clicked.
    func selectionScroll(for id: TranscriptSegment.ID, findIsOpen: Bool) -> SelectionScroll {
        guard shouldScrollToCurrentSegment(id) else { return .none }
        if findIsOpen { return .reveal }
        return scrubState != nil || player?.timeControlStatus == .playing ? .follow : .none
    }

    func suspendFollowing() {
        if following { following = false }
    }

    func resumeFollowing() {
        if !following { following = true }
    }

    private func noteClick(on id: TranscriptSegment.ID) {
        if id != currentSegmentID { clickedSegmentID = id }
    }

    // MARK: - Rules

    /// Where Skip silences seeks from a gap of at least `minimumGap`: just before the next segment, or the end after the last; nil inside speech.
    nonisolated static func silenceSkipTarget(
        at time: Double,
        in segments: [TranscriptSegment],
        duration: Double,
        minimumGap: Double = 0.5,
        lead: Double = 0.1
    ) -> Double? {
        var spokenUntil: Double?
        var next: TranscriptSegment?
        for segment in segments {
            if segment.start > time {
                next = segment
                break
            }
            spokenUntil = max(spokenUntil ?? segment.end, segment.end)
        }
        if let spokenUntil, spokenUntil >= time { return nil }
        let silenceStart = spokenUntil ?? 0
        let silenceEnd: Double
        let target: Double
        if let next {
            silenceEnd = next.start
            target = max(silenceStart, next.start - lead)
        } else {
            guard spokenUntil != nil, duration > 0 else { return nil }
            silenceEnd = duration
            target = duration
        }
        guard silenceEnd - silenceStart >= minimumGap, target - time > 0.05 else { return nil }
        return target
    }

    nonisolated static func skipTarget(current: Double, by delta: Double) -> Double {
        max(0, current + delta)
    }

    // The time label rounds to whole seconds, so it reads the end from half a second before the real end.
    nonisolated static func playbackIsAtEnd(current: Double, duration: Double) -> Bool {
        guard duration > 0 else { return false }
        return current >= duration - 0.05 || current.rounded() >= duration.rounded()
    }
}
