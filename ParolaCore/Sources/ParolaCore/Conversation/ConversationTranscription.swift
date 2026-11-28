import Foundation
import os

/// A conversation recorded with one file per speaker, transcribed into one transcript.
public enum ConversationTranscription {
    /// The share of the progress the tracks' transcriptions take; the mixdown takes the rest.
    static let transcribingShare = 0.95

    /// Transcribes each track on its own, with the options' model and language and no speaker detection, then merges
    /// them by start time, every line under its track's speaker, leaving out a voice that only leaked into another
    /// microphone. The tracks are taken to start at the same moment. With `mixdown`, an .m4a path, the tracks mixed
    /// into one file are written there; its folder is made if missing, and a cancel or a failure leaves neither behind.
    /// A track that fails ends the run with a ``ConversationTrackFailure`` naming it.
    public static func run(
        tracks: [ConversationTrack],
        options: TranscriptionOptions,
        session: TranscriptionSession,
        mixdown: URL?,
        downloadProgress: (@Sendable (Double) -> Void)? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Transcript {
        if let problem = ConversationTracks.problem(in: tracks) { throw problem }
        var options = options
        options.diarize = false
        options.expectedSpeakers = nil
        options.speakerSides = nil
        var parts: [ConversationMerge.Part] = []
        for (index, track) in tracks.enumerated() {
            try Task.checkCancellation()
            let duration = await AsyncTimeout.run(FileReadDeadline.header) { await FileAudioSource(url: track.url).estimatedDuration() } ?? nil
            let step = TrackProgress(index: index, count: tracks.count, duration: duration, report: progress)
            do {
                let transcript = try await session.transcribe(
                    source: FileAudioSource(url: track.url),
                    options: options,
                    downloadProgress: downloadProgress,
                    progressHandler: { step.reached($0) },
                    stageHandler: { step.entered($0) }
                )
                parts.append(ConversationMerge.Part(speaker: track.speaker, transcript: transcript))
            } catch {
                if isCancellation(error) { throw error }
                throw ConversationTrackFailure(track: track, underlying: error)
            }
        }
        progress?(transcribingShare)
        let levels = try await mixed(tracks, into: mixdown)
        progress?(1)
        return ConversationMerge.merge(parts, levels: levels)
    }

    /// Off the Swift pool, as the reads and the encode block their thread for as long as they take; a cancel stops them
    /// at the next chunk.
    private static func mixed(_ tracks: [ConversationTrack], into destination: URL?) async throws -> TrackLevels {
        let copies = try await openableCopies(of: tracks)
        defer { discard(copies) }
        let readable = zip(tracks, copies).map { track, copy in ConversationTrack(url: copy ?? track.url, speaker: track.speaker) }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        try mixing(readable, into: destination) { cancelled.withLock { $0 } }
                    })
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    /// A folder the mixdown needs is made here, and goes again with the file when the mix does not finish.
    private static func mixing(_ tracks: [ConversationTrack], into destination: URL?, isCancelled: () -> Bool) throws -> TrackLevels {
        if isCancelled() { throw CancellationError() }
        let folder = destination?.deletingLastPathComponent()
        let madeFolder = folder.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false
        if let folder, madeFolder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        do {
            return try ConversationMixdown.mix(tracks, into: destination, isCancelled: isCancelled)
        } catch {
            if let folder, madeFolder { try? FileManager.default.removeItem(at: folder) }
            throw error
        }
    }

    /// A copy AVFoundation opens of each track only ffmpeg reads, as the engines get one; nil for the rest.
    private static func openableCopies(of tracks: [ConversationTrack]) async throws -> [URL?] {
        var copies: [URL?] = []
        #if os(macOS)
        do {
            for track in tracks {
                guard MediaConversion.needsConversion(track.url) else {
                    copies.append(nil)
                    continue
                }
                do {
                    copies.append(try await MediaConversion.openableCopy(
                        of: track.url, ffmpeg: MediaConversion.ffmpegPath(), clock: SuspendingClock()
                    ))
                } catch {
                    if isCancellation(error) { throw error }
                    throw ConversationTrackFailure(track: track, underlying: error)
                }
            }
        } catch {
            discard(copies)
            throw error
        }
        #else
        copies = tracks.map { _ in nil }
        #endif
        return copies
    }

    private static func discard(_ copies: [URL?]) {
        #if os(macOS)
        for copy in copies.compactMap({ $0 }) { MediaConversion.discard(copy) }
        #endif
    }
}

/// One track's part of a conversation's progress: its decode, as a share of all the tracks. A check after the decode
/// reports its own seconds from zero, which would send the bar back, so it adds nothing.
private struct TrackProgress: Sendable {
    let index: Int
    let count: Int
    let duration: Double?
    let report: (@Sendable (Double) -> Void)?
    private let checking = OSAllocatedUnfairLock(initialState: false)

    init(index: Int, count: Int, duration: Double?, report: (@Sendable (Double) -> Void)?) {
        self.index = index
        self.count = count
        self.duration = duration
        self.report = report
        report?(share(of: 0))
    }

    func reached(_ seconds: Double) {
        guard let duration, duration > 0, !checking.withLock({ $0 }) else { return }
        report?(share(of: min(1, max(0, seconds / duration))))
    }

    func entered(_ stage: TranscribeStage) {
        if stage == .checkingLanguages || stage == .checkingSignOffs { checking.withLock { $0 = true } }
    }

    private func share(of fraction: Double) -> Double {
        (Double(index) + fraction) / Double(count) * ConversationTranscription.transcribingShare
    }
}
