import AVFoundation
import Foundation
@preconcurrency import FluidAudio

/// A file's audio as the parts an online service is sent: 16 kHz mono AAC, each short enough for the service's
/// upload limit, cut in the quietest stretch shortly before a part would grow too long.
enum CloudAudioParts {
    struct Part: Sendable, Equatable {
        let url: URL
        let start: Double
        let seconds: Double
    }

    static let sampleRate = ParakeetWindows.sampleRate
    static let bitRate = 48_000
    /// What one second takes once encoded, container included, with room to spare: measured at 6.4 kB.
    static let bytesPerSecond = 7_000.0
    /// Ten minutes keeps each upload, and the wait on it, short whatever the limit.
    static let longestPartSeconds = 600.0
    static let frameSeconds = ParakeetWindows.frameSeconds
    /// Half a second of level, so the cut lands in a pause rather than between two syllables.
    static let pauseFrames = 25

    static func longestPart(uploadLimitBytes: Int) -> Double {
        min(longestPartSeconds, Double(uploadLimitBytes) / bytesPerSecond)
    }

    /// The frames to cut at, for `levels` in dBFS per frame: each part at most `longestFrames` long, each cut on the
    /// quietest half second in the `searchFrames` before that length runs out.
    static func cuts(levels: [Float], longestFrames: Int, searchFrames: Int) -> [Int] {
        guard longestFrames > 1 else { return [] }
        var cuts: [Int] = []
        var start = 0
        while levels.count - start > longestFrames {
            let end = start + longestFrames
            let from = max(start + 1, end - max(1, searchFrames))
            cuts.append(quietest(in: from..<end, of: levels))
            start = cuts[cuts.count - 1]
        }
        return cuts
    }

    /// Among half seconds equally quiet, the quietest frame wins, then the later one, which keeps the part longer.
    private static func quietest(in range: Range<Int>, of levels: [Float]) -> Int {
        let half = pauseFrames / 2
        var best = range.upperBound - 1
        var bestMean = Float.infinity
        var bestLevel = Float.infinity
        for frame in range {
            let window = levels[max(0, frame - half)..<min(levels.count, frame + half + 1)]
            let mean = window.reduce(0, +) / Float(window.count)
            let quieter = mean < bestMean - 0.01
            let asQuiet = abs(mean - bestMean) <= 0.01 && levels[frame] <= bestLevel
            if quieter || asQuiet {
                best = frame
                bestMean = mean
                bestLevel = levels[frame]
            }
        }
        return best
    }

    /// Reads `url` once into 16 kHz mono, plans the cuts and writes every part into `folder` before anything is sent,
    /// so a file that can't be read fails here and never half way through the uploads.
    static func write(
        _ url: URL,
        longestSeconds: Double,
        searchSeconds: Double = 60,
        uploadLimitBytes: Int,
        into folder: URL
    ) throws -> [Part] {
        let source = try AudioSourceFactory().makeDiskBackedSource(from: url, targetSampleRate: sampleRate).source
        defer { source.cleanup() }
        let levels = try ParakeetTranscriber.levels(of: source)
        let frameSamples = ParakeetWindows.frameSamples
        let cutFrames = cuts(
            levels: levels,
            longestFrames: Int(longestSeconds / frameSeconds),
            searchFrames: Int(min(searchSeconds, longestSeconds / 2) / frameSeconds)
        )
        let bounds = [0] + cutFrames.map { min(source.sampleCount, $0 * frameSamples) } + [source.sampleCount]
        var parts: [Part] = []
        for index in 0..<(bounds.count - 1) where bounds[index + 1] > bounds[index] {
            try Task.checkCancellation()
            let target = folder.appendingPathComponent(String(format: "part-%03d.m4a", index + 1))
            try encode(source, from: bounds[index], to: bounds[index + 1], into: target)
            let size = (try FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int) ?? 0
            guard size <= uploadLimitBytes else { throw CloudAudioPartsError.tooLarge }
            parts.append(Part(
                url: target,
                start: Double(bounds[index]) / Double(sampleRate),
                seconds: Double(bounds[index + 1] - bounds[index]) / Double(sampleRate)
            ))
        }
        return parts
    }

    private static let blockSamples = sampleRate * 10

    private static func encode(_ source: some AudioSampleSource, from start: Int, to end: Int, into target: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Double(sampleRate),
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: bitRate,
        ]
        let file = try AVAudioFile(forWriting: target, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(blockSamples)),
              let channel = buffer.floatChannelData?[0]
        else { throw CloudAudioPartsError.unwritable }
        var offset = start
        while offset < end {
            let count = min(blockSamples, end - offset)
            try source.copySamples(into: channel, offset: offset, count: count)
            buffer.frameLength = AVAudioFrameCount(count)
            try file.write(from: buffer)
            offset += count
        }
    }
}

enum CloudAudioPartsError: Error {
    case tooLarge
    case unwritable
}
