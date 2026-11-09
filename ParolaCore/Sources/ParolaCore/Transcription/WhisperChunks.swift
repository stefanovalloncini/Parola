import Accelerate
import Foundation
@preconcurrency import WhisperKit

/// WhisperKit decodes each VAD chunk as if the recording ended at its cut. Where the cut falls in a pause full of noise,
/// turbo takes the noise before the padding for speech and writes lines nobody said: over IT babble10 the chunk at
/// 147.8 s ended in "Non si può essere un'esplorazione" three times. A chunk cut in such a pause is decoded with the audio
/// after it, so the pause reads as one, and keeps what it heard before the cut. A chunk cut in a quiet pause is decoded
/// as WhisperKit decodes it.
enum WhisperChunks {
    struct Piece: Equatable, Sendable {
        /// Samples: where the chunk starts and where it was cut.
        var start: Int
        var end: Int
        /// How far its decode hears, past `end` when the cut is in a noisy pause.
        var heardTo: Int
    }

    /// Seconds of audio after a noisy cut that its chunk is decoded with. On the bench 4 s took IT babble10 from 15 % to
    /// 4.8 %; 8 s reached 4.2 % but cost English babble two points, as Whisper read more of each chunk anew.
    static let lookahead = 4.0
    /// A pause at least this many dB under the recording's speech ends a chunk cleanly. Babble, cafe and street noise sit
    /// 4 to 18 dB under it; a far-field reverb tail sits at 19 to 21, a meeting room at 22 to 30, and neither gets lines
    /// invented over it, while reading past them cost far-field Italian three points.
    static let quietPause: Float = 18
    /// Seconds: a line starting this close to the cut is the next chunk's.
    static let cutMargin: Float = 0.3
    static let frameSeconds = 0.1
    /// Seconds either side of a cut its pause is measured over.
    static let pauseReach = 0.5

    static func pieces(
        _ chunks: [Range<Int>],
        in samples: [Float],
        sampleRate: Int = WhisperKit.sampleRate,
        lookahead: Double = lookahead,
        quietPause: Float = quietPause
    ) -> [Piece] {
        let frame = max(1, Int(frameSeconds * Double(sampleRate)))
        let levels = frameLevels(samples, frame: frame)
        let speech = percentile(levels, 0.9)
        let reach = max(1, Int(pauseReach / frameSeconds))
        return chunks.map { chunk in
            let plain = Piece(start: chunk.lowerBound, end: chunk.upperBound, heardTo: chunk.upperBound)
            guard chunk.upperBound < samples.count, let speech,
                  let pause = pauseLevel(at: chunk.upperBound / frame, levels: levels, reach: reach),
                  pause > speech - quietPause else { return plain }
            let heardTo = min(samples.count, chunk.upperBound + Int(lookahead * Double(sampleRate)))
            return Piece(start: chunk.lowerBound, end: chunk.upperBound, heardTo: heardTo)
        }
    }

    /// One decode of the piece's audio, whose seeking stops where the chunk was cut. A piece heard past its cut times its
    /// words, so a line running over the cut can be cut with it.
    static func options(_ options: DecodingOptions, for piece: Piece, sampleRate: Int = WhisperKit.sampleRate) -> DecodingOptions {
        var options = options
        options.chunkingStrategy = ChunkingStrategy.none
        options.clipTimestamps = []
        guard piece.heardTo > piece.end else { return options }
        options.windowClipTime += Float(piece.heardTo - piece.end) / Float(sampleRate)
        options.wordTimestamps = true
        return options
    }

    /// The piece's lines on the recording's clock, cut where the chunk was. A timed word belongs to the side of the cut
    /// its middle is on; an untimed line starting just short of the cut is the next chunk's. `keepsWords` is whether the
    /// run asked for word timings, which a piece heard past its cut has whether or not.
    static func kept(
        _ segments: [TranscriptionSegment],
        of piece: Piece,
        keepsWords: Bool,
        sampleRate: Int = WhisperKit.sampleRate
    ) -> [TranscriptionSegment] {
        let offset = Float(piece.start) / Float(sampleRate)
        let shifted = segments.map { TranscriptionUtilities.updateSegmentTimings(segment: $0, seekTime: offset) }
        guard piece.heardTo > piece.end else { return shifted }
        let cut = Float(piece.end) / Float(sampleRate)
        return shifted.compactMap { segment in
            var kept = segment
            if !keepsWords { kept.words = nil }
            guard let words = segment.words, !words.isEmpty else {
                return segment.start < cut - cutMargin ? kept : nil
            }
            let before = words.prefix { ($0.start + $0.end) / 2 < cut }
            guard let last = before.last else { return nil }
            guard before.count < words.count else { return kept }
            kept.text = before.map(\.word).joined()
            kept.end = last.end
            if keepsWords { kept.words = Array(before) }
            return kept
        }
    }

    /// A decode heard past its cut that opens this late has stepped over the chunk's speech, as turbo did over street
    /// noise; the chunk is decoded again as WhisperKit would, where `SkippedOpeningRescue` can see the step.
    static func opensLate(_ segments: [TranscriptionSegment]) -> Bool {
        guard let first = segments.first else { return false }
        return first.start >= SkippedOpeningRescue.minimumOpening
    }

    /// WhisperKit's own VAD chunking, with each chunk cut in a noisy pause decoded as `pieces` says. Nil when the
    /// recording can't be chunked, as WhisperKit's own run reports it.
    static func transcribe(
        _ samples: [Float],
        options: DecodingOptions,
        kit: WhisperKit
    ) async -> [TranscriptionResult]? {
        let window = kit.featureExtractor.windowSamples ?? Constants.defaultWindowSamples
        guard samples.count > window, options.chunkingStrategy == .vad else {
            return await kit.transcribe(audioArrays: [samples], decodeOptions: options, callback: nil).first ?? nil
        }
        let chunks: [Range<Int>]
        do {
            chunks = try await VADAudioChunker(vad: kit.voiceActivityDetector ?? EnergyVAD())
                .chunkAll(audioArray: samples, maxChunkLength: window, decodeOptions: options)
                .map { $0.seekOffsetIndex..<($0.seekOffsetIndex + $0.audioSamples.count) }
        } catch {
            ParolaLog.error(.engineWhisperKit, "splitting the recording at its pauses failed", [.error: .error(error)])
            return nil
        }
        var pieces = Self.pieces(chunks, in: samples)
        var results = await decode(pieces, of: samples, options: options, kit: kit)
        let late = pieces.indices.filter { index in
            guard pieces[index].heardTo > pieces[index].end, case .success(let decoded) = results[index] else { return false }
            return opensLate(decoded.flatMap(\.segments))
        }
        if !late.isEmpty, !Task.isCancelled {
            ParolaLog.info(.engineWhisperKit, "decoded chunks again that opened past their speech", [.count: .int(late.count)])
            for index in late { pieces[index].heardTo = pieces[index].end }
            for (index, result) in zip(late, await decode(late.map { pieces[$0] }, of: samples, options: options, kit: kit)) {
                results[index] = result
            }
        }
        var outcomes: [TranscriptionResult] = []
        for (piece, result) in zip(pieces, results) {
            guard case .success(let decoded) = result else { continue }
            for outcome in decoded {
                outcome.seekTime = Float(piece.start) / Float(WhisperKit.sampleRate)
                outcome.segments = kept(outcome.segments, of: piece, keepsWords: options.wordTimestamps)
                outcomes.append(outcome)
            }
        }
        return outcomes
    }

    private static func decode(
        _ pieces: [Piece],
        of samples: [Float],
        options: DecodingOptions,
        kit: WhisperKit
    ) async -> [Result<[TranscriptionResult], any Error>] {
        await kit.transcribeWithOptions(
            audioArrays: pieces.map { Array(samples[$0.start..<$0.heardTo]) },
            decodeOptionsArray: pieces.map { Self.options(options, for: $0) },
            seekOffsets: pieces.map(\.start),
            callback: nil
        )
    }

    /// dB of each frame's RMS.
    static func frameLevels(_ samples: [Float], frame: Int) -> [Float] {
        let count = samples.count / frame
        guard count > 0 else { return [] }
        return samples.withUnsafeBufferPointer { buffer in
            (0..<count).map { index in
                var rms: Float = 0
                vDSP_rmsqv(buffer.baseAddress! + index * frame, 1, &rms, vDSP_Length(frame))
                return 20 * log10(max(rms, 1e-7))
            }
        }
    }

    /// The quietest three frames in a row within `reach` frames of `frame`.
    static func pauseLevel(at frame: Int, levels: [Float], reach: Int) -> Float? {
        let lower = max(0, frame - reach), upper = min(levels.count, frame + reach)
        guard upper - lower >= 3 else { return nil }
        return (lower...(upper - 3)).map { (levels[$0] + levels[$0 + 1] + levels[$0 + 2]) / 3 }.min()
    }

    static func percentile(_ levels: [Float], _ share: Double) -> Float? {
        guard !levels.isEmpty else { return nil }
        let sorted = levels.sorted()
        return sorted[min(sorted.count - 1, Int(share * Double(sorted.count - 1)))]
    }
}
