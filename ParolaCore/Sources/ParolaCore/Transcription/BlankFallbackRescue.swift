import Foundation
@preconcurrency import WhisperKit

/// WhisperKit retries a window at a higher temperature when its greedy decode repeats itself, and an empty retry passes
/// every check, so a short line the model loops on comes back as nothing. Such a window, when its audio holds voice, is
/// decoded again greedily with no retries and the loop folded to one copy. A line that loops on inside itself gets the
/// same second decode, or its loop cut; so does a retry that still repeats itself, as a retry is a loop sampled at random.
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
        let loops = segments.map { RepetitionLoop.cuttingRunaway($0) ?? retriedLoop($0, options: options) }
        guard loops.contains(where: { $0 != nil })
            || (options.temperatureFallbackCount > 0 && segments.contains(where: { isBlankFallback($0, options: options) }))
            || segments.contains(where: { isPunctuationOnly($0, options: options) })
        else { return segments }
        var out: [TranscriptionSegment] = []
        for (segment, loop) in zip(segments, loops) {
            if let loop {
                out += try await redecodedLoop(
                    segment, cut: loop, in: samples, options: options, speechFloor: speechFloor, sampleRate: sampleRate, decode: decode
                )
                continue
            }
            if isPunctuationOnly(segment, options: options) {
                out += try await redecodedPunctuation(
                    segment, in: samples, options: options, sampleRate: sampleRate, decode: decode
                )
                continue
            }
            guard options.temperatureFallbackCount > 0, isBlankFallback(segment, options: options),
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

    /// A looping line is decoded again on its own, where retries are allowed and its audio holds voice;
    /// a decode that loops again, or comes back unsure or empty, leaves the loop cut to one copy.
    private static func redecodedLoop(
        _ segment: TranscriptionSegment,
        cut: TranscriptionSegment,
        in samples: [Float],
        options: DecodingOptions,
        speechFloor: Double?,
        sampleRate: Int,
        decode: Decode
    ) async throws -> [TranscriptionSegment] {
        guard options.temperatureFallbackCount > 0,
              let span = span(of: segment, sampleCount: samples.count, sampleRate: sampleRate),
              hasSpeech(samples, in: span, floor: speechFloor, sampleRate: sampleRate) else { return [cut] }
        let redecoded: [TranscriptionSegment]
        do {
            redecoded = try await decode(Array(samples[span]), greedy(options))
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            ParolaLog.error(.engineWhisperKit, "decoding a looping line again failed", [.error: .error(error)])
            return [cut]
        }
        let kept = redecoded.filter { confident($0, options: options) }
        guard kept.contains(where: { !SpokenText.normalized($0.text).isEmpty }),
              !kept.contains(where: { RepetitionLoop.cuttingRunaway($0) != nil }) else {
            ParolaLog.info(.engineWhisperKit, "cut a looping line to one copy", [.offset: .seconds(Double(segment.start))])
            return [cut]
        }
        ParolaLog.info(
            .engineWhisperKit, "decoded a looping line again",
            [.offset: .seconds(Double(segment.start)), .count: .int(kept.count)]
        )
        return kept.map { shifted($0, bySamples: span.lowerBound, sampleRate: sampleRate) }
    }

    /// A greedy window that wrote only punctuation over someone talking is decoded again with the tokens it wrote held back.
    /// Subtitles open a sentence joined midway with "...", and a recording that starts mid-sentence had its opening written
    /// as " ..." alone, the window closed on it; held back, the same decode wrote the talk. A sign-off is what it
    /// writes over a window it can't follow, and stays out.
    private static func redecodedPunctuation(
        _ segment: TranscriptionSegment,
        in samples: [Float],
        options: DecodingOptions,
        sampleRate: Int,
        decode: Decode
    ) async throws -> [TranscriptionSegment] {
        guard let span = span(of: segment, sampleCount: samples.count, sampleRate: sampleRate),
              PitchedVoice.holdsVoice(samples[span], sampleRate: Double(sampleRate)) else { return [segment] }
        var held = greedy(options)
        // WhisperKit leaves its special tokens out of `suppressTokens` itself.
        held.suppressTokens += segment.tokens
        let redecoded: [TranscriptionSegment]
        do {
            redecoded = try await decode(Array(samples[span]), held)
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            ParolaLog.error(.engineWhisperKit, "decoding a window of punctuation again failed", [.error: .error(error)])
            return [segment]
        }
        let kept = RepetitionLoop.collapsed(redecoded.filter {
            confident($0, options: options) && !SpokenText.normalized($0.text).isEmpty && !WhisperChunks.isSignOff($0)
        })
        guard !kept.isEmpty else { return [segment] }
        ParolaLog.info(
            .engineWhisperKit, "decoded a window again that wrote only punctuation",
            [.offset: .seconds(Double(segment.start)), .count: .int(kept.count)]
        )
        return kept.map { shifted($0, bySamples: span.lowerBound, sampleRate: sampleRate) }
    }

    /// The streaming decode with the same rescue, run on the audio it was handed.
    static func rescuing(_ transcribe: @escaping StreamingRealtimeLoop.Transcribe) -> StreamingRealtimeLoop.Transcribe {
        { samples, options, progress in
            let result = try await transcribe(samples, options, progress)
            result.segments = try await rescued(result.segments, in: samples, options: options) { window, greedy in
                let started = ContinuousClock.now
                defer { StopTrace.ended(.rescueDecode, since: started, [.audioSeconds: .seconds(Double(window.count) / Double(WhisperKit.sampleRate))]) }
                // A slice of the decode's audio, so the windows it reads aren't where the take's are.
                return try await StreamingRealtimeLoop.$decodedFrom.withValue(nil) {
                    try await transcribe(window, greedy, progress).segments
                }
            }
            return result
        }
    }

    /// A line the greedy decode looped on comes back from WhisperKit's retries at a higher temperature, and the retry is
    /// sampled: the loop's words in a new order, a phrase still repeated back to back. Its first copy, or nil.
    static func retriedLoop(_ segment: TranscriptionSegment, options: DecodingOptions) -> TranscriptionSegment? {
        guard segment.temperature > options.temperature,
              let folded = RepetitionLoop.collapsed([segment]).first,
              folded.text != segment.text else { return nil }
        return folded
    }

    static func isPunctuationOnly(_ segment: TranscriptionSegment, options: DecodingOptions) -> Bool {
        segment.temperature <= options.temperature && SpokenText.normalized(segment.text).isEmpty
            && !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func isBlankFallback(_ segment: TranscriptionSegment, options: DecodingOptions) -> Bool {
        segment.temperature > options.temperature && SpokenText.normalized(segment.text).isEmpty
    }

    /// A greedy decode the model wasn't sure of stays rejected: over noise that is the usual hallucination.
    static func confident(_ segment: TranscriptionSegment, options: DecodingOptions) -> Bool {
        options.logProbThreshold.map { segment.avgLogprob >= $0 } ?? true
    }

    static func greedy(_ options: DecodingOptions) -> DecodingOptions {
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

    static func hasSpeech(_ samples: [Float], in span: Range<Int>, floor: Double?, sampleRate: Int) -> Bool {
        guard VoiceActivity.hasVoicedRun(in: samples[span], sampleRate: sampleRate) else { return false }
        guard let floor else { return true }
        let window = AudioProbeWindow(
            start: Double(span.lowerBound) / Double(sampleRate), duration: Double(span.count) / Double(sampleRate)
        )
        return ProbeAudioExtractor.energy(of: window, in: samples, sampleRate: Double(sampleRate)) >= floor
    }

    static func shifted(_ segment: TranscriptionSegment, bySamples offset: Int, sampleRate: Int) -> TranscriptionSegment {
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
