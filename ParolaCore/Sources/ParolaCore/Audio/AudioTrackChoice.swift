import AVFoundation
import Foundation

/// Which of a file's audio tracks a transcription reads. The engines decode a file's first audio track, which is not
/// always the one a player plays.
enum AudioTrackChoice: Sendable, Equatable {
    /// One audio track, a file AVFoundation can't lay out, or a first track that is what a player plays.
    case asIs
    /// Other tracks, such as video, and no audio among them.
    case noAudioTrack
    /// `heardByPlayer` is false when the player's own pick is silent from start to end and these tracks replace it.
    case tracks([CMPersistentTrackID], heardByPlayer: Bool)

    struct Layout: Sendable, Equatable {
        struct AudioTrack: Sendable, Equatable {
            var id: CMPersistentTrackID
            var isEnabled: Bool
        }

        var audio: [AudioTrack]
        var alternateGroups: [[CMPersistentTrackID]] = []
        var hasOtherTracks = false
        var seconds = 0.0
    }

    /// Enabled tracks, one per alternate group, else the first; and what a silent pick gives way to: other enabled tracks or its alternates.
    static func playerPick(in layout: Layout) -> (pick: [CMPersistentTrackID], fallbacks: [CMPersistentTrackID]) {
        var pick: [CMPersistentTrackID] = []
        for track in layout.audio where track.isEnabled {
            let group = layout.alternateGroups.first { $0.contains(track.id) } ?? []
            if group.contains(where: pick.contains) { continue }
            pick.append(track.id)
        }
        if pick.isEmpty, let first = layout.audio.first { pick = [first.id] }
        let pickedGroups = layout.alternateGroups.filter { $0.contains(where: pick.contains) }
        let fallbacks = layout.audio.filter { track in
            !pick.contains(track.id) && (track.isEnabled || pickedGroups.contains { $0.contains(track.id) })
        }.map(\.id)
        return (pick, fallbacks)
    }

    static func choose(
        for url: URL,
        deadline: Duration = FileReadDeadline.header,
        clock: any Clock<Duration> = SuspendingClock()
    ) async -> AudioTrackChoice {
        let asset = AVURLAsset(url: url)
        let loaded = await AsyncTimeout.run(deadline, clock: clock) { await layout(of: asset) }
        guard let layout = loaded ?? nil else { return .asIs }
        guard let first = layout.audio.first else { return layout.hasOtherTracks ? .noAudioTrack : .asIs }
        guard layout.audio.count > 1 else { return .asIs }
        let (pick, fallbacks) = playerPick(in: layout)
        if !fallbacks.isEmpty, await AudioTrackSound.isSilent(url, tracks: pick, seconds: layout.seconds, deadline: deadline, clock: clock) == true {
            for fallback in fallbacks
            where await AudioTrackSound.isSilent(url, tracks: [fallback], seconds: layout.seconds, deadline: deadline, clock: clock) == false {
                return .tracks([fallback], heardByPlayer: false)
            }
        }
        return pick == [first.id] ? .asIs : .tracks(pick, heardByPlayer: true)
    }

    private static func layout(of asset: AVURLAsset) async -> Layout? {
        do {
            let tracks = try await asset.load(.tracks)
            var layout = Layout(audio: [])
            for track in tracks {
                guard track.mediaType == .audio else {
                    layout.hasOtherTracks = true
                    continue
                }
                layout.audio.append(Layout.AudioTrack(id: track.trackID, isEnabled: try await track.load(.isEnabled)))
            }
            guard layout.audio.count > 1 else { return layout }
            layout.alternateGroups = try await asset.load(.trackGroups).map { $0.trackIDs.map(\.int32Value) }
            layout.seconds = try await asset.load(.duration).seconds
            return layout
        } catch {
            return nil
        }
    }
}

/// Whether tracks are silent, from two-second reads spread across the file, against the same floor the recording meter
/// takes for sound.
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

/// An AAC copy of some of a file's audio tracks, mixed as a player mixes them.
enum AudioTrackCopy {
    struct OutOfTime: Error {}

    /// Bounded like a decode of the whole file, since the export is one.
    static func make(
        of url: URL, tracks ids: [CMPersistentTrackID], to output: URL, clock: any Clock<Duration> = SuspendingClock()
    ) async throws {
        let seconds = await AsyncTimeout.run(FileReadDeadline.header, clock: clock) {
            try? await AVURLAsset(url: url).load(.duration).seconds
        } ?? nil
        let outcome = await AsyncTimeout.run(FileReadDeadline.forDecoding(url, durationSeconds: seconds), clock: clock) { () async -> (any Error)? in
            do {
                try await export(url, tracks: ids, to: output)
                return nil
            } catch {
                return error
            }
        }
        try Task.checkCancellation()
        guard let outcome else { throw OutOfTime() }
        if let outcome { throw outcome }
    }

    private static func export(_ url: URL, tracks ids: [CMPersistentTrackID], to output: URL) async throws {
        let asset = AVURLAsset(url: url)
        let composition = AVMutableComposition()
        for track in try await asset.loadTracks(withMediaType: .audio) where ids.contains(track.trackID) {
            let range = try await track.load(.timeRange)
            guard let added = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw LoudnessPeaks.MeasureError.unreadable
            }
            try added.insertTimeRange(range, of: track, at: range.start)
        }
        guard !composition.tracks.isEmpty,
              let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A)
        else { throw LoudnessPeaks.MeasureError.unreadable }
        try await session.export(to: output, as: .m4a)
    }
}
