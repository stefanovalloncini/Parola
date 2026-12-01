import Foundation
import os

/// A conversation recorded with one file per speaker, transcribed into one transcript.
public enum ConversationTranscription {
    /// The share of the progress the tracks' transcriptions take; the mixdown takes the rest.
    static let transcribingShare = 0.95

    /// One track's run: the file, the options, and where its progress, stages and decoded copy go.
    struct TrackCall: Sendable {
        let source: FileAudioSource
        let options: TranscriptionOptions
        let progress: @Sendable (Double) -> Void
        let stage: @Sendable (TranscribeStage) -> Void
        let keepsReadCopy: @Sendable (URL) -> Void
    }

    typealias TrackTranscriber = @Sendable (TrackCall) async throws -> Transcript

    /// Transcribes each track on its own, with the options' model and language and no speaker detection, then merges
    /// them by start time, every line under its track's speaker, leaving out a voice that only leaked into another
    /// microphone. The tracks are taken to start at the same moment. With `mixdown`, an .m4a path, the tracks mixed
    /// into one file are written there; its folder is made if missing, and a cancel or a failure leaves neither behind.
    /// A track whose file can't be read ends the run with a ``ConversationTrackFailure`` naming it.
    public static func run(
        tracks: [ConversationTrack],
        options: TranscriptionOptions,
        session: TranscriptionSession,
        mixdown: URL?,
        downloadProgress: (@Sendable (Double) -> Void)? = nil,
        progress: (@Sendable (Double) -> Void)? = nil,
        stage: (@Sendable (TranscribeStage) -> Void)? = nil
    ) async throws -> Transcript {
        try await run(
            tracks: tracks, options: options, session: session, mixdown: mixdown, downloadProgress: downloadProgress,
            progress: progress, stage: stage, afterMixChunk: nil
        )
    }

    static func run(
        tracks: [ConversationTrack],
        options: TranscriptionOptions,
        session: TranscriptionSession,
        mixdown: URL?,
        downloadProgress: (@Sendable (Double) -> Void)? = nil,
        progress: (@Sendable (Double) -> Void)? = nil,
        stage: (@Sendable (TranscribeStage) -> Void)? = nil,
        afterMixChunk: (@Sendable () throws -> Void)?
    ) async throws -> Transcript {
        try await run(
            tracks: tracks, options: options, mixdown: mixdown, preflight: Preflight(session: session), progress: progress, stage: stage,
            afterMixChunk: afterMixChunk
        ) { call in
            try await session.transcribe(
                source: call.source, options: call.options, downloadProgress: downloadProgress,
                progressHandler: call.progress, stageHandler: call.stage, keepsReadCopy: call.keepsReadCopy
            )
        }
    }

    /// How the tracks are checked before the first one is transcribed: on the session's read deadline, with its ffmpeg.
    struct Preflight: Sendable {
        var deadline: Duration = FileReadDeadline.header
        var clock: any Clock<Duration> = SuspendingClock()
        var ffmpeg: @Sendable () -> String? = TranscriptionSession.defaultFFmpegPath
    }

    static func run(
        tracks: [ConversationTrack],
        options: TranscriptionOptions,
        mixdown: URL?,
        preflight: Preflight = Preflight(),
        progress: (@Sendable (Double) -> Void)?,
        stage: (@Sendable (TranscribeStage) -> Void)?,
        afterMixChunk: (@Sendable () throws -> Void)? = nil,
        transcribe: TrackTranscriber
    ) async throws -> Transcript {
        if let problem = ConversationTracks.problem(in: tracks) { throw problem }
        var options = options
        options.diarize = false
        options.expectedSpeakers = nil
        options.speakerSides = nil
        let rates = try await checked(tracks, preflight: preflight)
        // Not offActorThrowingIO: its check for a cancel after the hop would drop a folder already made and held.
        let workspace = try await offActorIO { Result { try Workspace(mixdown: mixdown, rate: ConversationMixdown.rate(for: rates)) } }.get()
        let copies = OSAllocatedUnfairLock(initialState: [URL?](repeating: nil, count: tracks.count))
        do {
            var parts: [ConversationMerge.Part] = []
            for (index, track) in tracks.enumerated() {
                try Task.checkCancellation()
                let duration = await AsyncTimeout.run(FileReadDeadline.header) { await FileAudioSource(url: track.url).estimatedDuration() } ?? nil
                let step = TrackProgress(index: index, count: tracks.count, duration: duration, report: progress)
                stage?(.transcribing)
                let call = TrackCall(
                    source: FileAudioSource(url: track.url), options: options, progress: { step.reached($0) },
                    stage: { step.entered($0) }, keepsReadCopy: { copy in copies.withLock { $0[index] = copy } }
                )
                do {
                    parts.append(ConversationMerge.Part(speaker: track.speaker, transcript: try await transcribe(call)))
                } catch {
                    guard isAboutTheFile(error) else { throw error }
                    throw ConversationTrackFailure(track: track, underlying: error)
                }
            }
            progress?(transcribingShare)
            stage?(.mixingTracks)
            let read = zip(tracks, copies.withLock { $0 }).map { track, copy in ConversationTrack(url: copy ?? track.url, speaker: track.speaker) }
            let levels = try await mixed(read, into: mixdown, progress: progress, afterChunk: afterMixChunk)
            progress?(1)
            let held = copies.withLock { $0 }
            await offActorIO { workspace.end(failed: false); discard(held) }
            return ConversationMerge.merge(parts, levels: levels)
        } catch {
            let held = copies.withLock { $0 }
            await offActorIO { workspace.end(failed: true); discard(held) }
            throw error
        }
    }

    /// Errors that are about a track's file; a model, download or engine failure is no track's fault.
    static func isAboutTheFile(_ error: any Error) -> Bool {
        if let parola = error as? ParolaError {
            switch parola {
            case .fileMissing, .unreadableFile, .fileReadTimedOut, .audioLoadFailed, .unsupportedAudioFormat: return true
            default: return false
            }
        }
        let domain = (error as NSError).domain
        return domain == NSCocoaErrorDomain || domain == NSOSStatusErrorDomain || domain == "com.apple.coreaudio.avfaudio"
    }

    /// Before any track runs: the same file twice through a link, a container only ffmpeg reads with no ffmpeg, a file that won't open.
    private static func checked(_ tracks: [ConversationTrack], preflight: Preflight) async throws -> [Double] {
        var files: [String] = []
        for track in tracks {
            files.append(try await bounded(track, preflight) { ConversationTracks.resolvedFile(of: track.url) })
        }
        if let problem = ConversationTracks.problem(in: tracks, files: files) { throw problem }
        var rates: [Double] = []
        for track in tracks {
            if let opened = try await bounded(track, preflight, { try rate(of: track, ffmpeg: preflight.ffmpeg) }) { rates.append(opened) }
        }
        return rates
    }

    /// One track's read off the pool, on a read deadline of its own, ended at once by a cancel; running out of time names the track.
    private static func bounded<T: Sendable>(
        _ track: ConversationTrack, _ preflight: Preflight, _ read: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let outcome = await AsyncTimeout.run(preflight.deadline, clock: preflight.clock) { () async -> Result<T, any Error> in
            do {
                return .success(try await abandonableOffPool(read))
            } catch {
                return .failure(error)
            }
        }
        try Task.checkCancellation()
        guard let outcome else {
            throw ConversationTrackFailure(track: track, underlying: ParolaError.fileReadTimedOut(name: track.url.lastPathComponent))
        }
        return try outcome.get()
    }

    /// Nil for a container only ffmpeg reads, which the session converts before the mix opens it.
    private static func rate(of track: ConversationTrack, ffmpeg: @Sendable () -> String?) throws -> Double? {
        guard opensAsIs(track.url) else {
            guard ffmpeg() != nil else {
                let missing = ParolaError.unreadableFile(name: track.url.lastPathComponent, reason: FixedFailureText.fileNeedsFFmpeg)
                throw ConversationTrackFailure(track: track, underlying: missing)
            }
            return nil
        }
        return try ConversationMixdown.sampleRate(of: track)
    }

    /// A container only ffmpeg reads is opened when the session converts it, and mixed from that copy.
    private static func opensAsIs(_ url: URL) -> Bool {
        #if os(macOS)
        !MediaConversion.needsConversion(url)
        #else
        true
        #endif
    }

    /// A cancel stops the mix at its next chunk.
    private static func mixed(
        _ tracks: [ConversationTrack],
        into destination: URL?,
        progress: (@Sendable (Double) -> Void)?,
        afterChunk: (@Sendable () throws -> Void)?
    ) async throws -> TrackLevels {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await offActorThrowingIO {
                try ConversationMixdown.mix(
                    tracks, into: destination, isCancelled: { cancelled.withLock { $0 } },
                    progress: { progress?(transcribingShare + (1 - transcribingShare) * $0) }, afterChunk: afterChunk
                )
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    /// GCD, as `offActorThrowingIO`, except that a cancel ends the wait at once and leaves a parked open to return on its own.
    private static func abandonableOffPool<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let waiting = OSAllocatedUnfairLock<CheckedContinuation<T, any Error>?>(initialState: nil)
        let take: @Sendable () -> CheckedContinuation<T, any Error>? = {
            waiting.withLock { continuation in
                defer { continuation = nil }
                return continuation
            }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.withLock { $0 = continuation }
                if Task.isCancelled {
                    take()?.resume(throwing: CancellationError())
                    return
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = Result { try work() }
                    take()?.resume(with: result)
                }
            }
        } onCancel: {
            take()?.resume(throwing: CancellationError())
        }
    }

    private static func discard(_ copies: [URL?]) {
        for copy in copies.compactMap({ $0 }) { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
    }

    /// The mixdown's folder for the length of a run: made by it or not, and held so no sweep takes it meanwhile.
    private struct Workspace: Sendable {
        let made: URL?
        let hold: ConversationScratch.Hold?

        init(mixdown: URL?, rate: Double) throws {
            guard let mixdown else {
                made = nil
                hold = nil
                return
            }
            let folder = mixdown.deletingLastPathComponent()
            let existed = FileManager.default.fileExists(atPath: folder.path)
            if !existed { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            let hold = ConversationScratch.hold(folder)
            do {
                try ConversationMixdown.checkWriter(at: mixdown, rate: rate)
            } catch {
                hold?.release()
                if !existed { try? FileManager.default.removeItem(at: folder) }
                throw error
            }
            made = existed ? nil : folder
            self.hold = hold
        }

        /// A failed or cancelled run takes away the folder it made; it reads and writes the disk, so off the Swift pool.
        func end(failed: Bool) {
            if failed, let made { try? FileManager.default.removeItem(at: made) }
            hold?.release()
        }
    }
}

/// One track's part of a conversation's progress; a check after the decode restarts its seconds from zero, so it adds nothing.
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

extension ConversationTranscription.Preflight {
    init(session: TranscriptionSession) {
        self.init(deadline: session.fileReadDeadline, clock: session.fileReadClock, ffmpeg: session.ffmpegPath)
    }
}
