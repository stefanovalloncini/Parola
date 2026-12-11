import Foundation
import SwiftUI
import AVFoundation
import ParolaCore

extension AppModel {

    func wireTranscriptSurfaces() {
        playback.skipsSilences = { [weak self] in self?.settings.skipSilences ?? false }
        playback.onStartedPlaying = { [weak self] in self?.readAloud.mediaStartedPlaying() }
        playback.onSelectionChanged = { [weak self] in
            guard let self, let pending = pendingSegmentEditID, pending != playback.currentSegmentID else { return }
            pendingSegmentEditID = nil
        }
        playback.onRateChanged = { [weak self] rate in self?.settings.playbackRate = rate }
        playback.publishNowPlaying(to: nowPlayingOwner.lane()) { [weak self] in self?.nowPlayingTitle ?? "" }
        playback.refusesRemoteCommands = { [weak self] in self?.readAloud.nowPlayingRefused ?? false }
        find.onSelect = { [weak self] id in self?.playback.currentSegmentID = id }
        find.beforeScan = { [weak self] in self?.flushTranscriptText() }
        find.onQueryScanned = { [weak self] query in
            guard let self, settings.lastFindQuery != query else { return }
            settings.lastFindQuery = query
        }
    }

    /// What Now Playing names while the main window's transcript plays.
    var nowPlayingTitle: String {
        selectedEntryID.flatMap { libraryEntry(id: $0) }.map { LibraryEntryDisplay.listTitle(for: $0, showsAITitle: settings.showAITitles) }
            ?? String(localized: "Transcript")
    }

    // MARK: - The main window's playback, kept under the names the app and its tests know

    var player: AVPlayer? {
        get { playback.player }
        set { playback.player = newValue }
    }

    var currentTimeSeconds: Double {
        get { playback.currentTime }
        set { playback.currentTime = newValue }
    }

    var isPlaying: Bool {
        get { playback.isPlaying }
        set { playback.isPlaying = newValue }
    }

    var currentSegmentID: TranscriptSegment.ID? {
        get { playback.currentSegmentID }
        set { playback.currentSegmentID = newValue }
    }

    var currentWordID: WordTiming.ID? {
        get { playback.currentWordID }
        set { playback.currentWordID = newValue }
    }

    /// A segment a search result asked the transcript to open on. The write lands before the route
    /// builds the transcript view, so the view scrolls to this on appear; it holds the selection
    /// against the player's ticks until playback starts.
    var pendingRevealSegmentID: TranscriptSegment.ID? {
        get { playback.pendingRevealSegmentID }
        set { playback.pendingRevealSegmentID = newValue }
    }

    var currentSegmentIndex: Int? {
        get { playback.currentSegmentIndex }
        set { playback.currentSegmentIndex = newValue }
    }

    /// What the menus read, so a playing transcript's segment ticks don't redraw them.
    var hasCurrentSegment: Bool { playback.hasCurrentSegment }
    var hasFavoriteTarget: Bool { playback.hasCurrentSegment || playback.hasKeyFocusedSegment }

    func togglePlayPause() { playback.togglePlayPause() }

    func seekPlayer(to seconds: Double, precise: Bool = true) { playback.seek(to: seconds, precise: precise) }

    func seek(to segment: TranscriptSegment) { playback.play(from: segment) }

    func seekTo(seconds: Double) { playback.seekAndPlay(seconds: seconds) }

    func seekToSegment(id: TranscriptSegment.ID) { playback.chooseSegment(id: id) }

    func skip(by seconds: Double) { playback.skip(by: seconds) }

    func stepSegment(forward: Bool) { playback.step(forward: forward) }

    func updateCurrentSegment(time: Double) { playback.updateCurrentSegment(time: time) }

    func maybeSkipSilence(currentTime: Double) { playback.maybeSkipSilence(currentTime: currentTime) }

    func applyPlaybackRate(_ rate: Double) { playback.setRate(rate) }

    func chooseSegment(_ segment: TranscriptSegment) { playback.choose(segment) }

    // MARK: - What only the main window does around its player

    func tearDownPlayer() {
        playback.tearDown()
        playback.resetPosition()
        hasVideo = false
        mediaDurationSeconds = nil
        transcriptMatchesLoadedMedia = false
    }

    /// Declares that the loaded transcript describes the media the player holds, so that media's length wins.
    func adoptLoadedMediaDuration() {
        transcriptMatchesLoadedMedia = true
        applyLoadedMediaDuration()
    }

    func applyLoadedMediaDuration() {
        guard transcriptMatchesLoadedMedia,
              let duration = mediaDurationSeconds, duration > 0,
              var patched = transcript,
              abs((patched.durationSeconds ?? 0) - duration) > 0.05 else { return }
        patched.durationSeconds = duration
        transcript = patched
        // The assignment clears the flag through didSet, and the patched transcript still describes this media.
        transcriptMatchesLoadedMedia = true
        persistCorrectedDuration(duration)
    }

    // The manifest alone: rewriting transcript.json would move updatedAt for an edit the user never made.
    private func persistCorrectedDuration(_ seconds: Double) {
        guard let id = selectedEntryID else { return }
        // transcript.json keeps the old length, so every open re-patches; only the first one needs a write.
        if let stored = libraryEntry(id: id)?.durationSeconds, abs(stored - seconds) <= 0.05 { return }
        Task { [library] in
            guard (try? await library.setDurationSeconds(seconds, for: id)) != nil else { return }
            patchLibraryEntry(id: id) { $0.durationSeconds = seconds }
            // The patch misses a row the open's own refresh has yet to publish, and that listing predates the write.
            refreshLibrary()
        }
    }

    func installPlayer(for url: URL) {
        tearDownPlayer()
        playback.install(url: url)
        playerInstallToken &+= 1
        let token = playerInstallToken
        Task { [weak self] in
            // An asset load on an unreachable file parks a work-queue thread that no cancel
            // reaches, so the wait is bounded and the thread abandoned on expiry.
            let loaded = await AsyncTimeout.run(FileReadDeadline.header) {
                await Self.loadAssetInfo(url: url)
            }
            guard let self, let loaded, self.playerInstallToken == token else { return }
            self.hasVideo = loaded.hasVideo
            if let assetDuration = loaded.durationSeconds, assetDuration.isFinite, assetDuration > 0 {
                self.mediaDurationSeconds = assetDuration
                self.applyLoadedMediaDuration()
            }
        }
    }

    private struct LoadedAssetInfo: Sendable {
        var hasVideo: Bool
        var durationSeconds: Double?
    }

    private nonisolated static func loadAssetInfo(url: URL) async -> LoadedAssetInfo {
        let asset = AVURLAsset(url: url)
        let tracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds)
        return LoadedAssetInfo(hasVideo: !tracks.isEmpty, durationSeconds: duration)
    }

    /// The same audio at a new path: where the listener was, and whether it was playing, carry over.
    func movePlayback(to url: URL) {
        let position = currentTimeSeconds
        let wasPlaying = isPlaying
        let matchedMedia = transcriptMatchesLoadedMedia
        sourceFileURL = url
        installPlayer(for: url)
        if matchedMedia { adoptLoadedMediaDuration() }
        if position > 0 { seekPlayer(to: position) }
        if wasPlaying { playback.play() }
    }

    /// Re-points playback at a finished run's own audio: an entry opened mid-run leaves the player on the entry's file.
    func restorePlaybackSource(_ url: URL) {
        guard sourceFileURL != url else { return }
        sourceFileURL = url
        installPlayer(for: url)
    }

    func seekTo(chapter: Chapter) {
        playback.seekAndPlay(seconds: chapter.start)
    }

    func handleAppResignedActive() {
        guard settings.pausePlayerOnAppHidden else { return }
        playback.pauseIfPlaying()
        for session in entryWindows.sessions.values { session.playback.pauseIfPlaying() }
    }
}
