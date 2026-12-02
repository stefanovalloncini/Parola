import Foundation
@preconcurrency import WhisperKit

/// The model picks a window's first timestamp itself: WhisperKit 1.0 takes `maxInitialTimestamp` and never applies it.
/// Over street noise turbo opened the chunk at 66.9 s on `<|20.00|>`, past an 18 s sentence, and WhisperKit stamped the
/// one line it wrote from the chunk's start. A window that opens that late over someone talking has the stretch it stepped
/// over decoded on its own, greedily; there the model starts where the speech does. Over a room's noise it stepped over
/// nothing, and the stretch decoded alone comes back as "Grazie.": the line only starts where the model opened it. A voice
/// softer than the recording's loudest is still someone talking, so the stretch's loudness doesn't count; the sign-offs a
/// decode of it writes over its quiet start stay out.
enum SkippedOpeningRescue {
    /// Seconds. Shorter openings are the model stepping over the pause a VAD chunk starts in: up to 6 s on the bench.
    static let minimumOpening: Float = 8

    static func rescued(
        _ segments: [TranscriptionSegment],
        in samples: [Float],
        options: DecodingOptions,
        timeTokenBegin: Int,
        sampleRate: Int = WhisperKit.sampleRate,
        decode: BlankFallbackRescue.Decode
    ) async throws -> [TranscriptionSegment] {
        var out: [TranscriptionSegment] = []
        var previousSeek: Int?
        for segment in segments {
            defer { previousSeek = segment.seek }
            guard segment.seek != previousSeek,
                  let opening = opening(of: segment, timeTokenBegin: timeTokenBegin), opening >= minimumOpening else {
                out.append(segment)
                continue
            }
            let windowStart = Float(segment.seek) / Float(sampleRate)
            let lower = max(0, segment.seek)
            let upper = min(samples.count, lower + Int(opening * Float(sampleRate)))
            guard upper > lower,
                  BlankFallbackRescue.hasSpeech(samples, in: lower..<upper, floor: nil, sampleRate: sampleRate),
                  PitchedVoice.holdsVoice(samples[lower..<upper], sampleRate: Double(sampleRate)) else {
                out.append(opened(segment, at: windowStart + opening))
                continue
            }
            let redecoded: [TranscriptionSegment]
            do {
                redecoded = try await decode(Array(samples[lower..<upper]), BlankFallbackRescue.greedy(options))
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                ParolaLog.error(.engineWhisperKit, "decoding a skipped opening failed", [.error: .error(error)])
                out.append(segment)
                continue
            }
            let kept = RepetitionLoop.collapsed(redecoded.filter {
                BlankFallbackRescue.confident($0, options: options) && !SpokenText.normalized($0.text).isEmpty
                    && !WhisperChunks.isSignOff($0)
            })
            guard !kept.isEmpty else {
                out.append(segment)
                continue
            }
            ParolaLog.info(
                .engineWhisperKit, "decoded the speech a window opened past",
                [.offset: .seconds(Double(windowStart)), .audioSeconds: .seconds(Double(opening)), .count: .int(kept.count)]
            )
            out += kept.map { BlankFallbackRescue.shifted($0, bySamples: lower, sampleRate: sampleRate) }
            out.append(opened(segment, at: windowStart + opening))
        }
        return out
    }

    /// The line starting where the model opened it, not where WhisperKit stamped it from.
    static func opened(_ segment: TranscriptionSegment, at seconds: Float) -> TranscriptionSegment {
        var opened = segment
        opened.start = min(segment.end, max(segment.start, seconds))
        return opened
    }

    /// Seconds from the window's start to the first timestamp the model wrote in it.
    static func opening(of segment: TranscriptionSegment, timeTokenBegin: Int) -> Float? {
        guard let first = segment.tokens.first(where: { $0 >= timeTokenBegin }) else { return nil }
        return Float(first - timeTokenBegin) * WhisperKit.secondsPerTimeToken
    }
}
