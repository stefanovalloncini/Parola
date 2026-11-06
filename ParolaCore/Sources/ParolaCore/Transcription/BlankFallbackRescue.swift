import Foundation
@preconcurrency import WhisperKit

/// WhisperKit retries a window at a higher temperature when its greedy decode repeats itself, and an empty retry passes
/// every check, so a short line the model loops on comes back as nothing. Such a window, when its audio holds voice, is
/// decoded again greedily with no retries and the loop folded to one copy.
enum BlankFallbackRescue {
    typealias Decode = @Sendable ([Float], DecodingOptions) async throws -> [TranscriptionSegment]

    /// `speechFloor` is the recording's silence floor, when the whole recording is at hand; the window must reach it too.
    static func rescued(
        _ segments: [TranscriptionSegment],
        in samples: [Float],
        options: DecodingOptions,
        speechFloor: Double? = nil,
        sampleRate: Int = WhisperKit.sampleRate,
        decode: Decode
    ) async throws -> [TranscriptionSegment] {
        guard options.temperatureFallbackCount > 0,
              segments.contains(where: { isBlankFallback($0, options: options) }) else { return segments }
        var out: [TranscriptionSegment] = []
        for segment in segments {
            guard isBlankFallback(segment, options: options),
                  let span = span(of: segment, sampleCount: samples.count, sampleRate: sampleRate),
                  hasSpeech(samples, in: span, floor: speechFloor, sampleRate: sampleRate) else {
                out.append(segment)
                continue
            }
            let redecoded: [TranscriptionSegment]
            do {
                redecoded = try await decode(Array(samples[span]), greedy(options))
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                ParolaLog.error(.engineWhisperKit, "decoding a blank window again failed", [.error: .error(error)])
                out.append(segment)
                continue
            }
            let kept = RepetitionLoop.collapsed(redecoded.filter { confident($0, options: options) })
            guard kept.contains(where: { !SpokenText.normalized($0.text).isEmpty }) else {
                out.append(segment)
                continue
            }
            ParolaLog.info(
                .engineWhisperKit, "decoded a window again that its retries left blank",
                [.offset: .seconds(Double(segment.start)), .count: .int(kept.count)]
            )
            out += kept.map { shifted($0, bySamples: span.lowerBound, sampleRate: sampleRate) }
        }
        return out
    }

    /// The streaming decode with the same rescue, run on the audio it was handed.
    static func rescuing(_ transcribe: @escaping StreamingRealtimeLoop.Transcribe) -> StreamingRealtimeLoop.Transcribe {
        { samples, options, progress in
            let result = try await transcribe(samples, options, progress)
            result.segments = try await rescued(result.segments, in: samples, options: options) { window, greedy in
                try await transcribe(window, greedy, progress).segments
            }
            return result
        }
    }

    static func isBlankFallback(_ segment: TranscriptionSegment, options: DecodingOptions) -> Bool {
        segment.temperature > options.temperature && SpokenText.normalized(segment.text).isEmpty
    }

    /// A greedy decode the model wasn't sure of stays rejected: over noise that is the usual hallucination.
    private static func confident(_ segment: TranscriptionSegment, options: DecodingOptions) -> Bool {
        options.logProbThreshold.map { segment.avgLogprob >= $0 } ?? true
    }

    private static func greedy(_ options: DecodingOptions) -> DecodingOptions {
        var greedy = options
        greedy.temperatureFallbackCount = 0
        greedy.clipTimestamps = []
        greedy.chunkingStrategy = nil
        return greedy
    }

    private static func span(of segment: TranscriptionSegment, sampleCount: Int, sampleRate: Int) -> Range<Int>? {
        let lower = max(0, Int(Double(segment.start) * Double(sampleRate)))
        let upper = min(sampleCount, Int(Double(segment.end) * Double(sampleRate)))
        return upper > lower ? lower..<upper : nil
    }

    private static func hasSpeech(_ samples: [Float], in span: Range<Int>, floor: Double?, sampleRate: Int) -> Bool {
        guard VoiceActivity.hasVoicedRun(in: samples[span], sampleRate: sampleRate) else { return false }
        guard let floor else { return true }
        let window = AudioProbeWindow(
            start: Double(span.lowerBound) / Double(sampleRate), duration: Double(span.count) / Double(sampleRate)
        )
        return ProbeAudioExtractor.energy(of: window, in: samples, sampleRate: Double(sampleRate)) >= floor
    }

    private static func shifted(_ segment: TranscriptionSegment, bySamples offset: Int, sampleRate: Int) -> TranscriptionSegment {
        let seconds = Float(offset) / Float(sampleRate)
        var shifted = segment
        shifted.seek += offset
        shifted.start += seconds
        shifted.end += seconds
        shifted.words = segment.words?.map { word in
            var moved = word
            moved.start += seconds
            moved.end += seconds
            return moved
        }
        return shifted
    }
}
