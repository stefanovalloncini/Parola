import AVFoundation
import Foundation
import Observation
import ParolaCore

/// Plays the recording as the trim would leave it, from the kept parts laid end to end; nothing is written for it.
@MainActor
@Observable
final class TrimPreview {
    static let around = 3.0

    private(set) var isPlaying = false
    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored private var built: (media: URL, kept: [Range<Double>])?
    @ObservationIgnored private var boundary: Any?
    @ObservationIgnored private var building: Task<Void, Never>?

    /// Plays the trimmed recording from `from` to `to`, in its own time; to its end when `to` is nil.
    func play(media: URL, kept: [Range<Double>], frames: VideoFrames? = nil, from: Double, to: Double?) {
        stop()
        building = Task { [weak self] in
            guard let self else { return }
            if built?.media != media || built?.kept != kept {
                guard let item = await Self.item(media: media, kept: kept, frames: frames), !Task.isCancelled else { return }
                player.replaceCurrentItem(with: item)
                built = (media, kept)
            }
            guard !Task.isCancelled else { return }
            _ = await player.seek(to: Self.time(max(0, from)), toleranceBefore: .zero, toleranceAfter: .zero)
            if let to {
                boundary = player.addBoundaryTimeObserver(forTimes: [NSValue(time: Self.time(to))], queue: .main) { [weak self] in
                    MainActor.assumeIsolated { self?.stop() }
                }
            }
            player.play()
            isPlaying = true
        }
    }

    /// Shows the trimmed recording at `time`, paused, for the picture of a recording that has one.
    func cue(media: URL, kept: [Range<Double>], frames: VideoFrames?, at time: Double) {
        guard !isPlaying else { return }
        building?.cancel()
        building = Task { [weak self] in
            guard let self else { return }
            if built?.media != media || built?.kept != kept {
                guard let item = await Self.item(media: media, kept: kept, frames: frames), !Task.isCancelled else { return }
                player.replaceCurrentItem(with: item)
                built = (media, kept)
            }
            guard !Task.isCancelled else { return }
            _ = await player.seek(to: Self.time(max(0, time)), toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func stop() {
        building?.cancel()
        building = nil
        player.pause()
        if let boundary { player.removeTimeObserver(boundary) }
        boundary = nil
        isPlaying = false
    }

    private static func item(media: URL, kept: [Range<Double>], frames: VideoFrames?) async -> AVPlayerItem? {
        let asset = AVURLAsset(url: media)
        let composition = AVMutableComposition()
        var at = CMTime.zero
        for span in VideoTrim.playerRanges(kept, frames: frames) {
            do {
                try await composition.insertTimeRange(span, of: asset, at: at)
            } catch {
                return nil
            }
            at = CMTimeAdd(at, span.duration)
        }
        return AVPlayerItem(asset: composition)
    }

    private static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 48_000)
    }
}
