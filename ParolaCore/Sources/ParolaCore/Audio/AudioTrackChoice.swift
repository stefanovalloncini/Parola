import AVFoundation
import Foundation

/// Which of a file's audio tracks a transcription reads. The engines decode a file's first audio track, which is not
/// always the one a player plays.
enum AudioTrackChoice: Sendable, Equatable {
    /// No audio track or one, a file AVFoundation can't lay out, or a first track that is what a player plays.
    case asIs
    case tracks([CMPersistentTrackID])

    struct Layout: Sendable, Equatable {
        struct AudioTrack: Sendable, Equatable {
            var id: CMPersistentTrackID
            var isEnabled: Bool
        }

        var audio: [AudioTrack]
        var alternateGroups: [[CMPersistentTrackID]] = []
        var seconds = 0.0
    }

    /// Enabled tracks, one per alternate group, else the first.
    static func playerPick(in layout: Layout) -> [CMPersistentTrackID] {
        var pick: [CMPersistentTrackID] = []
        for track in layout.audio where track.isEnabled {
            let group = layout.alternateGroups.first { $0.contains(track.id) } ?? []
            if group.contains(where: pick.contains) { continue }
            pick.append(track.id)
        }
        if pick.isEmpty, let first = layout.audio.first { pick = [first.id] }
        return pick
    }

    static func choose(
        for url: URL,
        deadline: Duration = FileReadDeadline.header,
        clock: any Clock<Duration> = SuspendingClock()
    ) async -> AudioTrackChoice {
        let asset = AVURLAsset(url: url)
        let loaded = await AsyncTimeout.run(deadline, clock: clock) { await layout(of: asset) }
        guard let layout = loaded ?? nil else { return .asIs }
        guard let first = layout.audio.first, layout.audio.count > 1 else { return .asIs }
        let pick = playerPick(in: layout)
        return pick == [first.id] ? .asIs : .tracks(pick)
    }

    private static func layout(of asset: AVURLAsset) async -> Layout? {
        do {
            let tracks = try await asset.load(.tracks)
            var layout = Layout(audio: [])
            for track in tracks where track.mediaType == .audio {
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
