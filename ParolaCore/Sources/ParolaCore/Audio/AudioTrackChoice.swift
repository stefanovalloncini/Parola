import AVFoundation
import Foundation

/// Which of a file's audio tracks a transcription reads: the engines decode the first, which a player may not play.
enum AudioTrackChoice: Sendable, Equatable {
    /// One audio track, a muxed stream, a file AVFoundation can't lay out, or a first track that is what a player plays.
    case asIs
    /// Other tracks, such as video, and no audio among them.
    case noAudioTrack
    /// `heardByPlayer` is false when the player's own pick is silent from start to end and these tracks replace it.
    case tracks([CMPersistentTrackID], heardByPlayer: Bool)

    struct Track: Sendable, Equatable {
        var id: CMPersistentTrackID
        var mediaType: AVMediaType
        var isEnabled = true
        var isEmpty = false
        /// Seconds of the file's timeline before the track's first sound.
        var start = 0.0

        /// The engines' decoder drops an empty stretch at the start, so every line would come that much too early.
        var startsLate: Bool { start >= 0.2 }
    }

    /// What the track list settles before any probe.
    enum Plan: Sendable, Equatable {
        case settled(AudioTrackChoice)
        case pick([CMPersistentTrackID], fallbacks: [CMPersistentTrackID], first: CMPersistentTrackID)
    }

    /// Whether tracks are silent all through; nil when they could not be read in time.
    typealias SilenceProbe = @Sendable (_ url: URL, _ tracks: [CMPersistentTrackID], _ seconds: Double) async -> Bool?

    /// The player's pick, and what a silent pick gives way to: other enabled tracks or its alternates.
    static func plan(_ tracks: [Track], alternateGroups: [[CMPersistentTrackID]] = []) -> Plan {
        // AVFoundation shows an MPEG program stream's sound only inside a muxed track.
        if tracks.contains(where: { $0.mediaType == .muxed }) { return .settled(.asIs) }
        let audio = tracks.filter { $0.mediaType == .audio }
        guard let first = audio.first else { return .settled(tracks.isEmpty ? .asIs : .noAudioTrack) }
        let playable = audio.filter { !$0.isEmpty }
        guard audio.count > 1, !playable.isEmpty else {
            return .settled(first.startsLate ? .tracks([first.id], heardByPlayer: true) : .asIs)
        }
        let pick = playerPick(playable, alternateGroups: alternateGroups)
        let pickedGroups = alternateGroups.filter { $0.contains(where: pick.contains) }
        let fallbacks = playable.filter { track in
            !pick.contains(track.id) && (track.isEnabled || pickedGroups.contains { $0.contains(track.id) })
        }.map(\.id)
        if fallbacks.isEmpty, pick == [first.id], !first.startsLate { return .settled(.asIs) }
        return .pick(pick, fallbacks: fallbacks, first: first.id)
    }

    /// The audio tracks a player plays together: enabled ones, one per alternate group, else the first.
    static func playerPick(_ audio: [Track], alternateGroups: [[CMPersistentTrackID]]) -> [CMPersistentTrackID] {
        var pick: [CMPersistentTrackID] = []
        for track in audio where track.isEnabled {
            let group = alternateGroups.first { $0.contains(track.id) } ?? []
            if group.contains(where: pick.contains) { continue }
            pick.append(track.id)
        }
        if pick.isEmpty, let first = audio.first { pick = [first.id] }
        return pick
    }

    /// A track picked by hand: read alone, and not what a player plays unless it is the player's own pick. nil when the file has no such track.
    static func plan(chosen id: CMPersistentTrackID, among tracks: [Track], alternateGroups: [[CMPersistentTrackID]] = []) -> AudioTrackChoice? {
        guard !tracks.contains(where: { $0.mediaType == .muxed }) else { return nil }
        let audio = tracks.filter { $0.mediaType == .audio }
        guard let first = audio.first, audio.contains(where: { $0.id == id && !$0.isEmpty }) else { return nil }
        let heard = playerPick(audio.filter { !$0.isEmpty }, alternateGroups: alternateGroups) == [id]
        return heard && first.id == id && !first.startsLate ? .asIs : .tracks([id], heardByPlayer: heard)
    }

    /// nil when the file has no track `chosen` names, or its tracks could not be read in time.
    static func choose(
        for url: URL,
        chosen: CMPersistentTrackID,
        deadline: Duration = FileReadDeadline.header,
        clock: any Clock<Duration> = SuspendingClock()
    ) async -> AudioTrackChoice? {
        let asset = AVURLAsset(url: url)
        let loaded = await AsyncTimeout.run(deadline, clock: clock) { await layout(of: asset) }
        guard let layout = loaded ?? nil else { return nil }
        return plan(chosen: chosen, among: layout.tracks, alternateGroups: layout.alternateGroups)
    }

    static func choose(
        for url: URL,
        deadline: Duration = FileReadDeadline.header,
        clock: any Clock<Duration> = SuspendingClock(),
        isSilent: SilenceProbe? = nil
    ) async -> AudioTrackChoice {
        let asset = AVURLAsset(url: url)
        let loaded = await AsyncTimeout.run(deadline, clock: clock) { await layout(of: asset) }
        guard let layout = loaded ?? nil else { return .asIs }
        let pick: [CMPersistentTrackID], fallbacks: [CMPersistentTrackID], first: CMPersistentTrackID
        switch plan(layout.tracks, alternateGroups: layout.alternateGroups) {
        case .settled(let choice): return choice
        case .pick(let picked, let others, let firstTrack): (pick, fallbacks, first) = (picked, others, firstTrack)
        }
        let isSilent = isSilent ?? { url, tracks, seconds in
            await AudioTrackSound.isSilent(url, tracks: tracks, seconds: seconds, deadline: deadline, clock: clock)
        }
        if !fallbacks.isEmpty, await isSilent(url, pick, layout.seconds) == true {
            for fallback in fallbacks where await isSilent(url, [fallback], layout.seconds) == false {
                return .tracks([fallback], heardByPlayer: false)
            }
        }
        let startsLate = layout.tracks.contains { $0.id == first && $0.startsLate }
        return pick == [first] && !startsLate ? .asIs : .tracks(pick, heardByPlayer: true)
    }

    private struct Layout: Sendable {
        var tracks: [Track]
        var alternateGroups: [[CMPersistentTrackID]] = []
        var seconds = 0.0
    }

    private static func layout(of asset: AVURLAsset) async -> Layout? {
        do {
            let all = try await asset.load(.tracks)
            var layout = Layout(tracks: all.map { Track(id: $0.trackID, mediaType: $0.mediaType) })
            guard layout.tracks.contains(where: { $0.mediaType == .audio }) else { return layout }
            for (index, track) in all.enumerated() where track.mediaType == .audio {
                let (enabled, range, segments) = try await track.load(.isEnabled, .timeRange, .segments)
                layout.tracks[index].isEnabled = enabled
                if let opening = segments.first, opening.isEmpty { layout.tracks[index].start = opening.timeMapping.target.duration.seconds }
                layout.tracks[index].isEmpty = range.duration.seconds.isNaN || range.duration.seconds <= 0
            }
            layout.alternateGroups = try await asset.load(.trackGroups).map { $0.trackIDs.map(\.int32Value) }
            layout.seconds = try await asset.load(.duration).seconds
            return layout
        } catch {
            return nil
        }
    }
}

/// One audio track of a file, as a picker lists it.
public struct AudioTrackInfo: Sendable, Equatable, Identifiable {
    /// The track's id in the file, which ``TranscriptionOptions/audioTrack`` takes.
    public let id: Int32
    /// Its place among the file's audio tracks, from 1.
    public let number: Int
    /// A two-letter code where the file names the track's language; nil when it names none.
    public let languageCode: String?

    public init(id: Int32, number: Int, languageCode: String?) {
        self.id = id
        self.number = number
        self.languageCode = languageCode
    }
}

/// The audio tracks of a file that hold any sound, in the file's order.
public enum AudioTrackList {
    /// Empty when the file can't be read in time, or holds its sound in one muxed stream.
    public static func load(
        from url: URL, deadline: Duration = FileReadDeadline.header, clock: any Clock<Duration> = SuspendingClock()
    ) async -> [AudioTrackInfo] {
        let asset = AVURLAsset(url: url)
        let listed = await AsyncTimeout.run(deadline, clock: clock) { () async -> [AudioTrackInfo] in
            guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return [] }
            var listed: [AudioTrackInfo] = []
            for (index, track) in tracks.enumerated() {
                guard let loaded = try? await track.load(.timeRange, .extendedLanguageTag, .languageCode),
                      loaded.0.duration.seconds > 0 else { continue }
                listed.append(AudioTrackInfo(id: track.trackID, number: index + 1, languageCode: twoLetterCode(loaded.1 ?? loaded.2)))
            }
            return listed
        }
        return listed ?? []
    }

    /// Files name a language in three letters ("ita") or as a tag ("it-IT"); "und" names none.
    static func twoLetterCode(_ named: String?) -> String? {
        guard let named, !named.isEmpty, named != "und" else { return nil }
        let language = Locale.Language(identifier: named)
        return language.languageCode?.identifier(.alpha2) ?? language.languageCode?.identifier
    }
}

/// Whether tracks are silent, from two-second reads spread over the file, against the recording meter's floor for sound.
enum AudioTrackSound {
    static let windowSeconds = 2.0

    /// nil when the tracks could not be read in time.
    static func isSilent(
        _ url: URL,
        tracks ids: [CMPersistentTrackID],
        seconds: Double,
        deadline: Duration,
        clock: any Clock<Duration>
    ) async -> Bool? {
        let asset = AVURLAsset(url: url)
        let tracks = await AsyncTimeout.run(deadline, clock: clock) { () async -> LoadedTracks? in
            guard let all = try? await asset.loadTracks(withMediaType: .audio) else { return nil }
            return LoadedTracks(tracks: all.filter { ids.contains($0.trackID) })
        }
        guard let loaded = tracks ?? nil, !loaded.tracks.isEmpty else { return nil }
        let windows = ProbeWindowPlanner.candidates(duration: seconds, windowSeconds: windowSeconds)
        let read = await BoundedFileRead.run(deadline: deadline, clock: clock) { () -> Bool? in
            var readAny = false
            for window in windows {
                guard let loud = try? reachesFloor(asset, tracks: loaded.tracks, in: window) else { continue }
                if loud { return false }
                readAny = true
            }
            return readAny ? true : nil
        }
        guard case .done(let silent) = read else { return nil }
        return silent
    }

    // An AVAssetTrack is immutable once loaded, and only the one probe that loaded it reads it.
    private struct LoadedTracks: @unchecked Sendable {
        let tracks: [AVAssetTrack]
    }

    private static let rate = 16_000.0

    private static func reachesFloor(_ asset: AVURLAsset, tracks: [AVAssetTrack], in window: AudioProbeWindow) throws -> Bool {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: window.start, preferredTimescale: 600),
            duration: CMTime(seconds: window.duration, preferredTimescale: 600)
        )
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: rate,
        ])
        guard reader.canAdd(output) else { throw LoudnessPeaks.MeasureError.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? LoudnessPeaks.MeasureError.unreadable }
        defer { reader.cancelReading() }
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            if samples.count != count { samples = [Float](repeating: 0, count: count) }
            let copied = samples.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: bytes.baseAddress!)
            }
            guard copied == kCMBlockBufferNoErr else { throw LoudnessPeaks.MeasureError.unreadable }
            let meanSquare = samples.reduce(0) { $0 + $1 * $1 } / Float(count)
            if AudioLevel.normalised(rms: meanSquare.squareRoot()) >= LevelMeter.soundFloor { return true }
        }
        guard reader.status != .failed else { throw reader.error ?? LoudnessPeaks.MeasureError.unreadable }
        return false
    }
}

/// The engines' copy of some audio tracks: one as it is when its timing allows, else encoded; several mixed at the engines' rate.
enum AudioTrackCopy {
    enum Mode: String, Sendable, Equatable, LogSafe {
        case passthrough
        case encoded
        case mixed

        var logToken: String { rawValue }
    }

    struct Made: Sendable, Equatable {
        let url: URL
        let mode: Mode
    }

    struct OutOfTime: Error {}

    /// `base` takes the extension the copy needs; `passthrough` false asks for an encoded copy of a single track.
    typealias Maker = @Sendable (_ url: URL, _ tracks: [CMPersistentTrackID], _ base: URL, _ passthrough: Bool) async throws -> Made

    static let mixRate = 16_000.0

    /// Bounded like a decode of the whole file, the slowest the copy can be.
    static func make(
        of url: URL, tracks ids: [CMPersistentTrackID], to base: URL, passthrough: Bool = true,
        clock: any Clock<Duration> = SuspendingClock()
    ) async throws -> Made {
        let seconds = await AsyncTimeout.run(FileReadDeadline.header, clock: clock) {
            try? await AVURLAsset(url: url).load(.duration).seconds
        } ?? nil
        let deadline = FileReadDeadline.forDecoding(url, durationSeconds: seconds)
        let outcome = await AsyncTimeout.run(deadline, clock: clock) { () async -> Result<Made, any Error> in
            do {
                return .success(try await copy(url, tracks: ids, to: base, passthrough: passthrough, deadline: deadline))
            } catch {
                return .failure(error)
            }
        }
        try Task.checkCancellation()
        guard let outcome else { throw OutOfTime() }
        return try outcome.get()
    }

    private static func copy(
        _ url: URL, tracks ids: [CMPersistentTrackID], to base: URL, passthrough: Bool, deadline: Duration
    ) async throws -> Made {
        let asset = AVURLAsset(url: url)
        let composition = AVMutableComposition()
        var copied: [AVAssetTrack] = []
        for track in try await asset.loadTracks(withMediaType: .audio) where ids.contains(track.trackID) {
            let range = try await track.load(.timeRange)
            guard range.duration.seconds > 0 else { continue }
            guard let added = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw LoudnessPeaks.MeasureError.unreadable
            }
            try added.insertTimeRange(range, of: track, at: range.start)
            copied.append(track)
        }
        guard let first = copied.first, let fixed = composition.copy() as? AVComposition else { throw LoudnessPeaks.MeasureError.unreadable }
        guard copied.count == 1 else {
            let output = base.appendingPathExtension("wav")
            let frozen = Frozen(composition: fixed)
            try await LoudnessPeaks.bounded(deadline: deadline) { stop in try mixDown(frozen.composition, to: output, stop: stop) }
            return Made(url: output, mode: .mixed)
        }
        let output = base.appendingPathExtension("m4a")
        // The engines' decoder skips a leading empty edit, so only a track that starts at zero keeps its timing as it is.
        if passthrough, try await startsAtZero(first) {
            do {
                try await export(fixed, preset: AVAssetExportPresetPassthrough, as: .mp4, to: output)
                return Made(url: output, mode: .passthrough)
            } catch {
                try Task.checkCancellation()
                try? FileManager.default.removeItem(at: output)
            }
        }
        try await export(fixed, preset: AVAssetExportPresetAppleM4A, as: .m4a, to: output)
        return Made(url: output, mode: .encoded)
    }

    // An immutable copy of the composition, read by the one mix-down that made it and nothing else.
    private struct Frozen: @unchecked Sendable {
        let composition: AVComposition
    }

    private static func startsAtZero(_ track: AVAssetTrack) async throws -> Bool {
        let segments = try await track.load(.segments)
        guard segments.count == 1, let only = segments.first else { return false }
        return !only.isEmpty && only.timeMapping.target.start == .zero
    }

    private static func export(_ composition: AVComposition, preset: String, as type: AVFileType, to output: URL) async throws {
        guard let session = AVAssetExportSession(asset: composition, presetName: preset) else {
            throw LoudnessPeaks.MeasureError.unreadable
        }
        try await session.export(to: output, as: type)
    }

    /// Decodes and mixes without encoding again: a mix can't pass through, and the engines read 16 kHz mono anyway.
    private static func mixDown(_ composition: AVComposition, to output: URL, stop: LoudnessPeaks.StopFlag) throws {
        let reader = try AVAssetReader(asset: composition)
        let mix = AVAssetReaderAudioMixOutput(audioTracks: composition.tracks.filter { $0.mediaType == .audio }, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: mixRate,
        ])
        mix.alwaysCopiesSampleData = false
        guard reader.canAdd(mix),
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: mixRate, channels: 1, interleaved: true)
        else { throw LoudnessPeaks.MeasureError.unreadable }
        reader.add(mix)
        guard reader.startReading() else { throw reader.error ?? LoudnessPeaks.MeasureError.unreadable }
        let file = try AVAudioFile(forWriting: output, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        while let sample = mix.copyNextSampleBuffer() {
            if stop.isStopped {
                reader.cancelReading()
                throw CancellationError()
            }
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let bytes = CMBlockBufferGetDataLength(block)
            let frames = AVAudioFrameCount(bytes / MemoryLayout<Int16>.size)
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
                  let channel = buffer.int16ChannelData?[0]
            else { continue }
            guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: channel) == kCMBlockBufferNoErr else {
                throw LoudnessPeaks.MeasureError.unreadable
            }
            buffer.frameLength = frames
            try file.write(from: buffer)
        }
        guard reader.status == .completed else { throw reader.error ?? LoudnessPeaks.MeasureError.unreadable }
    }
}
