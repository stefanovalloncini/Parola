import Accelerate
import AVFoundation
import Foundation

/// A conversation's tracks played together as one file, and how loud each one is where.
enum ConversationMixdown {
    /// The rate the mix is written at: the highest among the tracks, up to what AAC takes.
    static let highestRate: Double = 48_000
    static let bitRate = 128_000

    /// Reads every track as one channel, silent past its end so all of them last as long as the longest, and returns their
    /// levels on the same windows. With `destination`, an .m4a path, it also writes their sum there, softly limited so
    /// crosstalk never clips; a cancel or a failure leaves nothing there. A video track gives its sound only.
    static func mix(_ tracks: [ConversationTrack], into destination: URL?, isCancelled: () -> Bool) throws -> TrackLevels {
        do {
            return try mixing(tracks, into: destination, isCancelled: isCancelled)
        } catch {
            if let destination { try? FileManager.default.removeItem(at: destination) }
            throw error
        }
    }

    private static func mixing(_ tracks: [ConversationTrack], into destination: URL?, isCancelled: () -> Bool) throws -> TrackLevels {
        let files = try tracks.map { track in
            do {
                return try AVAudioFile(forReading: track.url)
            } catch {
                throw ConversationTrackFailure(track: track, underlying: error)
            }
        }
        let rate = min(highestRate, files.map(\.processingFormat.sampleRate).max() ?? highestRate)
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
        let writer = try destination.map { try MixdownWriter(destination: $0, rate: rate) }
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
        }
        return levels.levels
    }

    /// The tracks added up, then shaped by the take's limiter wherever the sum would clip.
    static func sum(_ chunks: [[Float]], count: Int) -> [Float] {
        var mixed = [Float](repeating: 0, count: count)
        mixed.withUnsafeMutableBufferPointer { out in
            guard let base = out.baseAddress else { return }
            for chunk in chunks where chunk.count >= count {
                vDSP_vadd(base, 1, chunk, 1, base, 1, vDSP_Length(count))
            }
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
