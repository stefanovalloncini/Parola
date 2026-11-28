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
            tracks: tracks, options: options, mixdown: mixdown, progress: progress, stage: stage, afterMixChunk: afterMixChunk
        ) { call in
            try await session.transcribe(
                source: call.source, options: call.options, downloadProgress: downloadProgress,
                progressHandler: call.progress, stageHandler: call.stage, keepsReadCopy: call.keepsReadCopy
            )
        }
    }

    static func run(
        tracks: [ConversationTrack],
        options: TranscriptionOptions,
        mixdown: URL?,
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
        let copies = OSAllocatedUnfairLock(initialState: [URL?](repeating: nil, count: tracks.count))
        defer { discard(copies.withLock { $0 }) }
        let folder = try await offPool { try prepare(tracks, mixdown: mixdown) }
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
            return ConversationMerge.merge(parts, levels: levels)
        } catch {
            if let folder { try? FileManager.default.removeItem(at: folder) }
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

    /// Checks the tracks and the encoder before any transcription; returns the mixdown's folder when this made it.
    private static func prepare(_ tracks: [ConversationTrack], mixdown: URL?) throws -> URL? {
        let folder = mixdown?.deletingLastPathComponent()
        let madeFolder = folder.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false
        if let folder, madeFolder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        do {
            try ConversationMixdown.check(tracks, destination: mixdown, opensAsIs: opensAsIs)
        } catch {
            if let folder, madeFolder { try? FileManager.default.removeItem(at: folder) }
            throw error
        }
        return madeFolder ? folder : nil
    }

    /// A container only ffmpeg reads is checked when the session converts it, and mixed from that copy.
    private static func opensAsIs(_ url: URL) -> Bool {
        #if os(macOS)
        !MediaConversion.needsConversion(url)
        #else
        true
        #endif
    }

    /// Off the Swift pool, as the reads and the encode block their thread; a cancel stops them at the next chunk.
    private static func mixed(
        _ tracks: [ConversationTrack],
        into destination: URL?,
        progress: (@Sendable (Double) -> Void)?,
        afterChunk: (@Sendable () throws -> Void)?
    ) async throws -> TrackLevels {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await offPool {
                try ConversationMixdown.mix(
                    tracks, into: destination, isCancelled: { cancelled.withLock { $0 } },
                    progress: { progress?(transcribingShare + (1 - transcribingShare) * $0) }, afterChunk: afterChunk
                )
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    private static func offPool<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try work() }) }
        }
    }

    private static func discard(_ copies: [URL?]) {
        #if os(macOS)
        for copy in copies.compactMap({ $0 }) { MediaConversion.discard(copy) }
        #endif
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
