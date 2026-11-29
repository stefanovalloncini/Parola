import Accelerate
import AVFoundation
import Foundation

/// A conversation's tracks played together as one file, and how loud each one is where.
enum ConversationMixdown {
    static let bitRate = 128_000

    /// 48 kHz when a track has more than 44.1 kHz, else 44.1 kHz: Apple's AAC encoder refuses 128 kbps below 44.1 kHz.
    static func rate(for trackRates: [Double]) -> Double {
        (trackRates.max() ?? 0) > 44_100 ? 48_000 : 44_100
    }

    /// The rate of a track AVFoundation opens; a track it can't open fails here, naming it, before any transcription.
    static func sampleRate(of track: ConversationTrack) throws -> Double {
        try open(track).processingFormat.sampleRate
    }

    /// Opens the encoder where the mix will go and takes it away again, so a mix the encoder can't take fails first.
    static func checkWriter(at destination: URL, rate: Double) throws {
        _ = try MixdownWriter(destination: destination, rate: rate)
        try? FileManager.default.removeItem(at: destination)
    }

    /// The tracks' levels on shared windows, each silent past its end; with `destination` their sum goes there, or nothing does.
    static func mix(
        _ tracks: [ConversationTrack],
        into destination: URL?,
        isCancelled: () -> Bool,
        progress: ((Double) -> Void)? = nil,
        afterChunk: (() throws -> Void)? = nil
    ) throws -> TrackLevels {
        do {
            return try mixing(tracks, into: destination, isCancelled: isCancelled, progress: progress, afterChunk: afterChunk)
        } catch {
            if let destination { try? FileManager.default.removeItem(at: destination) }
            throw error
        }
    }

    private static func open(_ track: ConversationTrack) throws -> AVAudioFile {
        do {
            return try AVAudioFile(forReading: track.url)
        } catch {
            throw ConversationTrackFailure(track: track, underlying: error)
        }
    }

    private static func mixing(
        _ tracks: [ConversationTrack],
        into destination: URL?,
        isCancelled: () -> Bool,
        progress: ((Double) -> Void)?,
        afterChunk: (() throws -> Void)?
    ) throws -> TrackLevels {
        let files = try tracks.map(open)
        let rate = rate(for: files.map(\.processingFormat.sampleRate))
        let lengths = files.map { Int((Double($0.length) * rate / $0.processingFormat.sampleRate).rounded(.up)) }
        let frames = lengths.max() ?? 0
        var readers = try zip(files, lengths).map { file, length in
            StretchedReader(
                source: try MonoFileReader(file: file),
                plan: MixPlan(
                    macFrames: length, rate: rate, micFrames: Int(file.length), micRate: file.processingFormat.sampleRate,
                    offset: 0, tolerance: 0, trimsOverrun: false
                )
            )
        }
        var levels = TrackLevels.Builder(sampleRate: rate, tracks: tracks.count)
        let writer = try destination.map { destination in
            // The folder sat empty while the tracks ran, so the mix doesn't count on it still being there.
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            return try MixdownWriter(destination: destination, rate: rate)
        }
        var done = 0
        while done < frames {
            if isCancelled() { throw CancellationError() }
            let count = min(MeetingTakeMixer.chunkFrames, frames - done)
            let chunks = try readers.indices.map { index in
                do {
                    return try readers[index].next(count, startingAt: done)
                } catch {
                    throw ConversationTrackFailure(track: tracks[index], underlying: error)
                }
            }
            let flat = chunks.flatMap { $0 }
            flat.withUnsafeBufferPointer { all in
                levels.add(chunks.indices.map { UnsafeBufferPointer(rebasing: all[($0 * count)..<(($0 + 1) * count)]) })
            }
            try writer?.write(sum(chunks, count: count))
            done += count
            progress?(Double(done) / Double(frames))
            try afterChunk?()
        }
        return levels.levels
    }

    /// The tracks added up and scaled by one over the root of their number, then limited wherever the sum would still clip.
    static func sum(_ chunks: [[Float]], count: Int) -> [Float] {
        var mixed = [Float](repeating: 0, count: count)
        mixed.withUnsafeMutableBufferPointer { out in
            guard let base = out.baseAddress else { return }
            for chunk in chunks where chunk.count >= count {
                vDSP_vadd(base, 1, chunk, 1, base, 1, vDSP_Length(count))
            }
            var scale = 1 / Float(max(1, chunks.count)).squareRoot()
            vDSP_vsmul(base, 1, &scale, base, 1, vDSP_Length(count))
        }
        var peak: Float = 0
        vDSP_maxmgv(mixed, 1, &peak, vDSP_Length(count))
        guard peak > MeetingTakeMixer.limiterKnee || peak.isNaN else { return mixed }
        return mixed.map(MeetingTakeMixer.limited)
    }
}

/// The mixdown's one channel as AAC.
private struct MixdownWriter {
    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer

    init(destination: URL, rate: Double) throws {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(MeetingTakeMixer.chunkFrames)) else {
            throw ParolaError.audioLoadFailed(destination, underlying: "could not build the mix buffers")
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: ConversationMixdown.bitRate,
        ]
        file = try AVAudioFile(forWriting: destination, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        self.buffer = buffer
    }

    func write(_ samples: [Float]) throws {
        guard !samples.isEmpty, let channel = buffer.floatChannelData?[0] else { return }
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        try file.write(from: buffer)
    }
}
