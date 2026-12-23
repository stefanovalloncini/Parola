import Accelerate
import Foundation
import os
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
    /// Seconds: the stretch a moved cut goes to the middle of.
    static let quietStretch = 0.5
    /// A cut in noise moves only to a stretch at least this many dB quieter. Babble leaves stretches within a dB or two
    /// of each other all over a window, and moving between them cost IT babble10 two points.
    static let quieterBy: Float = 3
    /// No cut moves in a recording whose quietest tenth sits within this many dB of its speech: the noise is as loud as
    /// the voice and leaves no pause to find. Babble at 0 dB sits at 8.5, cafe at 5 dB at 11; moving EN babble0's cuts
    /// only changed which chunk turbo gave up on, from one temperature retry to six and 21 s to 35 s.
    static let minimumSpread: Float = 10
    /// A silence EnergyVAD hears whose loudest frame comes this close to the recording's speech holds speech. EnergyVAD's
    /// level is absolute (0.02 RMS, -34 dBFS); AMI ES2004d talks at -36 dBFS, so each window's second half read as one
    /// silence and was cut in its middle, inside a word at 64 of 98 cuts. The bench's quiet and far-field copies come within
    /// 3 to 6 dB; recordings at a normal level stay 9 dB or more under their speech and keep WhisperKit's cuts.
    static let heldSpeech: Float = 6
    /// WhisperKit's `VADAudioChunker` stops this many samples short of the end.
    static let endPadding = 16000

    /// WhisperKit's VAD chunking: a chunk is cut in the middle of the longest silence `vad` hears in the second half of
    /// its `window`, or at the window's end when it hears none. EnergyVAD's silence is an absolute level, and under cafe
    /// noise at 5 dB nothing falls below it: EN cafe was cut at 30 s sharp and inside sentences (74.0 s, 5 s into a
    /// line), and each side lost the words around the cut. A cut in a pause that `quietPause` calls noisy moves to the
    /// quietest `quietStretch` of the same half, where the sentences pause, when that is `quieterBy` quieter and the
    /// recording leaves pauses at all (`minimumSpread`). A silence that holds speech (`heldSpeech`) is cut at its quietest
    /// `quietStretch` instead of its middle. `moved` holds the cuts that moved out of noise.
    static func chunks(
        _ samples: [Float],
        window: Int,
        vad: VoiceActivityDetector,
        sampleRate: Int = WhisperKit.sampleRate,
        quietPause: Float = quietPause
    ) -> (chunks: [Range<Int>], moved: Set<Int>) {
        guard samples.count > window else { return ([0..<samples.count], []) }
        let frame = max(1, Int(frameSeconds * Double(sampleRate)))
        let levels = frameLevels(samples, frame: frame)
        let speech = percentile(levels, 0.9)
        let movesCuts = speech.flatMap { speech in percentile(levels, 0.1).map { speech - $0 >= minimumSpread } } ?? false
        let reach = max(1, Int(pauseReach / frameSeconds))
        let stretch = max(1, Int(quietStretch / frameSeconds))
        var chunks: [Range<Int>] = []
        var moved: Set<Int> = []
        var start = 0
        while start < samples.count - endPadding {
            var end = samples.count
            if start + window < samples.count {
                let middle = start + window / 2
                let silence = longestSilence(samples, from: middle, to: start + window, vad: vad)
                end = silence?.middle ?? (start + window)
                if let speech, let silence, let cut = quietestCut(
                    in: silence.span, middle: silence.middle, levels: levels, frame: frame, stretch: stretch,
                    below: speech - heldSpeech
                ) {
                    end = cut
                }
                if movesCuts, let speech, let pause = pauseLevel(at: end / frame, levels: levels, reach: reach),
                   pause > speech - quietPause,
                   let quiet = quietest(levels, frames: (middle + frame - 1) / frame..<(start + window) / frame, stretch: stretch) {
                    let cut = quiet * frame + stretch * frame / 2
                    if let level = pauseLevel(at: cut / frame, levels: levels, reach: reach), level < pause - quieterBy {
                        end = cut
                        moved.insert(cut)
                    }
                }
            }
            guard end > start else { break }
            chunks.append(start..<end)
            start = end
        }
        return (chunks, moved)
    }

    /// The longest silence `vad` hears between `lower` and `upper`, in samples, and its middle, where `VADAudioChunker` cuts.
    static func longestSilence(
        _ samples: [Float], from lower: Int, to upper: Int, vad: VoiceActivityDetector
    ) -> (span: Range<Int>, middle: Int)? {
        let activity = vad.voiceActivity(in: Array(samples[lower..<upper]))
        guard let silence = vad.findLongestSilence(in: activity) else { return nil }
        let sample = { lower + vad.voiceActivityIndexToAudioSampleIndex($0) }
        let middle = silence.startIndex + (silence.endIndex - silence.startIndex) / 2
        return (sample(silence.startIndex)..<sample(silence.endIndex), sample(middle))
    }

    /// The middle of the quietest `stretch` frames inside `silence` when its loudest frame reaches `below` and that stretch
    /// is `quieterBy` quieter than the one around `middle`, else nil: a cut already in the quiet stays where it is.
    static func quietestCut(
        in silence: Range<Int>, middle: Int, levels: [Float], frame: Int, stretch: Int, below: Float
    ) -> Int? {
        let first = (silence.lowerBound + frame - 1) / frame, last = min(levels.count, silence.upperBound / frame)
        guard first < last, let loudest = levels[first..<last].max(), loudest >= below,
              let quiet = quietest(levels, frames: first..<last, stretch: stretch) else { return nil }
        let level = { (start: Int) in levels[start..<(start + stretch)].reduce(0, +) / Float(stretch) }
        let around = min(max(first, middle / frame - stretch / 2), last - stretch)
        guard level(quiet) < level(around) - quieterBy else { return nil }
        return quiet * frame + stretch * frame / 2
    }

    /// The first frame of the quietest `stretch` frames in a row within `frames`.
    static func quietest(_ levels: [Float], frames: Range<Int>, stretch: Int) -> Int? {
        let upper = min(frames.upperBound, levels.count)
        guard upper - frames.lowerBound >= stretch else { return nil }
        var sum = levels[frames.lowerBound..<(frames.lowerBound + stretch)].reduce(0, +)
        var best = (frame: frames.lowerBound, sum: sum)
        for first in (frames.lowerBound + 1)..<(upper - stretch + 1) {
            sum += levels[first + stretch - 1] - levels[first - 1]
            if sum < best.sum { best = (first, sum) }
        }
        return best.frame
    }

    /// A cut `chunks` moved is heard past whatever its pause: it was moved out of noise, and a moved cut at 22 dB under the
    /// babble, read as the recording's end, got an English line invented over it.
    static func pieces(
        _ chunks: [Range<Int>],
        in samples: [Float],
        moved: Set<Int> = [],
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
            guard chunk.upperBound < samples.count else { return plain }
            if !moved.contains(chunk.upperBound) {
                guard let speech, let pause = pauseLevel(at: chunk.upperBound / frame, levels: levels, reach: reach),
                      pause > speech - quietPause else { return plain }
            }
            let heardTo = min(samples.count, chunk.upperBound + Int(lookahead * Double(sampleRate)))
            return Piece(start: chunk.lowerBound, end: chunk.upperBound, heardTo: heardTo)
        }
    }

    /// One decode of the piece's audio, whose seeking stops where the chunk was cut. A piece heard past its cut times its
    /// words, so a line running over the cut can be cut with it. A piece where nobody talks isn't retried.
    static func options(
        _ options: DecodingOptions, for piece: Piece, voiceless: Bool = false, sampleRate: Int = WhisperKit.sampleRate
    ) -> DecodingOptions {
        var options = options
        options.chunkingStrategy = ChunkingStrategy.none
        options.clipTimestamps = []
        if voiceless { options.temperatureFallbackCount = 0 }
        guard piece.heardTo > piece.end else { return options }
        options.windowClipTime += Float(piece.heardTo - piece.end) / Float(sampleRate)
        options.wordTimestamps = true
        return options
    }

    /// Whether no one talks in what the piece's decode hears: its most voiced second holds fewer voiced frames than a said
    /// sign-off does. WhisperKit 1.0 never measures how likely a window is to be silent, so over a memo's room noise a
    /// window that wrote nothing it was sure of climbed all its retries, hundreds of tokens for a stray word at most.
    static func holdsNoVoice(_ piece: Piece, in samples: [Float], sampleRate: Int = WhisperKit.sampleRate) -> Bool {
        let heard = samples[min(piece.start, samples.count)..<min(piece.heardTo, samples.count)]
        return (PitchedVoice.mostVoicedShare(in: heard, sampleRate: Double(sampleRate)) ?? 0) < ClosingHallucinations.leastVoicedShare
    }

    /// The lines of a decode over no voice that Whisper calls silence: those of a window it wasn't sure of or that looped,
    /// which it would have retried, go.
    static func heardAsSilence(_ decoded: [TranscriptionResult], options: DecodingOptions) -> [TranscriptionResult] {
        for outcome in decoded {
            outcome.segments = outcome.segments.filter { segment in
                options.logProbThreshold.map { segment.avgLogprob >= $0 } ?? true
                    && options.compressionRatioThreshold.map { segment.compressionRatio <= $0 } ?? true
            }
        }
        return decoded
    }

    /// Word tokens at the end of a decode that `stoppingLoops` reads for a loop.
    static let loopTail = 48

    /// A decode caught in a loop runs on to the token limit and is retried however it ends: on sparse memos such attempts
    /// took half of all the tokens decoded. One stops once its last `loopTail` words compress past twice the options'
    /// threshold and all its words past the threshold itself, so the words it wrote fail the same check. Talk that
    /// repeats itself for a while doesn't stop: stopped where its words first passed the threshold, a meeting's window
    /// passed the check on the words it had, and the rest of its talk was never decoded. `startOfTranscript` keeps a
    /// prompt's words out, as WhisperKit's own check does.
    static func stoppingLoops(
        _ options: DecodingOptions, wordsBelow specialTokenBegin: Int?, after startOfTranscript: Int?
    ) -> TranscriptionCallback? {
        guard let threshold = options.compressionRatioThreshold, let specialTokenBegin, let startOfTranscript else { return nil }
        return { progress in
            let opened = progress.tokens.lastIndex(of: startOfTranscript).map { $0 + 1 } ?? 0
            let words = progress.tokens[opened...].filter { $0 < specialTokenBegin }
            guard words.count >= loopTail,
                  TextUtilities.compressionRatio(of: Array(words.suffix(loopTail))) > 2 * threshold,
                  TextUtilities.compressionRatio(of: words) > threshold else { return nil }
            return false
        }
    }

    /// The piece's lines on the recording's clock, cut where the chunk was. A timed word belongs to the side of the cut
    /// its middle is on, as `seam` squares it with `opening`, the next chunk's first words; an untimed line starting just
    /// short of the cut is the next chunk's. A piece decoded only up to its cut heard nothing after it, so a line it starts
    /// there was made up over WhisperKit's padding. `keepsWords` is whether the run asked for word timings, which a piece
    /// heard past its cut has whether or not.
    static func kept(
        _ segments: [TranscriptionSegment],
        of piece: Piece,
        keepsWords: Bool,
        opening: [String] = [],
        sampleRate: Int = WhisperKit.sampleRate
    ) -> [TranscriptionSegment] {
        let offset = Float(piece.start) / Float(sampleRate)
        let shifted = segments.map { TranscriptionUtilities.updateSegmentTimings(segment: $0, seekTime: offset) }
        let cut = Float(piece.end) / Float(sampleRate)
        guard piece.heardTo > piece.end else { return shifted.filter { $0.start < cut } }
        let heard = shifted.flatMap { $0.words ?? [] }
        let before = heard.prefix { ($0.start + $0.end) / 2 < cut }.count
        let mend = seam(kept: heard[..<before].map(\.word), past: heard[before...].map(\.word), opening: opening)
        let limit = before + mend.restored - mend.doubled
        var first = 0
        return shifted.compactMap { segment in
            var kept = segment
            if !keepsWords { kept.words = nil }
            guard let words = segment.words, !words.isEmpty else {
                return segment.start < cut - cutMargin ? kept : nil
            }
            defer { first += words.count }
            let before = words.prefix(max(0, limit - first))
            guard let last = before.last else { return nil }
            guard before.count < words.count else { return kept }
            kept.text = before.map(\.word).joined()
            kept.end = last.end
            if keepsWords { kept.words = Array(before) }
            return kept
        }
    }

    /// How many of the next chunk's first words may come before it agrees with a piece heard past the cut.
    static let seamLead = 3
    /// Letters a single word needs to tie two decodes together on its own.
    static let anchorLetters = 5

    /// A piece heard past its cut and the next chunk both decode the seconds after the cut. Where they first agree, on two
    /// words in a row or one long word, says how the cut fell: words heard past it before that point, which the next chunk
    /// skipped, are `restored` ("in tutte le sue" was lost at a phone meeting's 16:09), and words kept before it that the
    /// next chunk wrote again ahead of that point are `doubled` (an "e" straddling the cut at 21:24 came out twice).
    static func seam(kept: [String], past: [String], opening: [String]) -> (restored: Int, doubled: Int) {
        let keyed = { (words: [String]) in words.indices.compactMap { index in
            let key = seamKey(words[index])
            return key.isEmpty ? nil : (key: key, index: index)
        } }
        let past = keyed(past), tail = keyed(kept), opening = keyed(opening).map(\.key)
        var anchor: (past: Int, opening: Int)?
        for lead in 0..<min(opening.count, seamLead + 1) {
            let found = past.indices.first { index in
                let run = zip(past[index...], opening[lead...]).prefix { $0.key == $1 }.count
                return run >= 2 || (run == 1 && past[index].key.count >= anchorLetters)
            }
            if let found, anchor.map({ found + lead < $0.past + $0.opening }) ?? true { anchor = (found, lead) }
        }
        guard let anchor else { return (0, 0) }
        if anchor.opening == 0 {
            let skipped = past[..<anchor.past].map(\.key)
            guard !skipped.isEmpty, tail.suffix(skipped.count).map(\.key) != skipped else { return (0, 0) }
            return (past[anchor.past].index, 0)
        }
        guard anchor.past == 0 else { return (0, 0) }
        let lead = opening[..<anchor.opening]
        guard let doubled = (1...lead.count).last(where: { length in
            tail.count >= length && tail.suffix(length).map(\.key) == Array(lead.suffix(length))
        }) else { return (0, 0) }
        return (0, kept.count - tail[tail.count - doubled].index)
    }

    static func seamKey(_ word: String) -> String {
        String(word.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// A decode heard past its cut that opens this late has stepped over the chunk's speech, as turbo did over street
    /// noise; the chunk is decoded again as WhisperKit would, where `SkippedOpeningRescue` can see the step.
    static func opensLate(_ segments: [TranscriptionSegment]) -> Bool {
        guard let first = segments.first else { return false }
        return first.start >= SkippedOpeningRescue.minimumOpening
    }

    /// A retry is sampled at random, and one that closes its window on a sign-off has WhisperKit take the rest of the
    /// window for silence: a phone meeting's opening came back as "Grazie a tutti." over 3 s, and the 23 s of talk after
    /// it were never decoded. A greedy decode can do the same, a sign-off stretched over the whole window, or any short
    /// line: a lesson's 28.9 s of talk came back as one "Thank you.", a memo's as a two-word reply. Where a piece closed
    /// that early, before audio that holds voice, the rest of the piece is a piece of its own; a closing pause short of
    /// `SkippedOpeningRescue.minimumOpening` is the chunk's own. After a short line that isn't a sign-off, the voice has to
    /// be someone talking, not a room's noise; so does it after a greedy sign-off alone in its window (`closesAlone`).
    static func rest(
        of piece: Piece,
        after segments: [TranscriptionSegment],
        in samples: [Float],
        options: DecodingOptions,
        sampleRate: Int = WhisperKit.sampleRate
    ) -> Piece? {
        let cut = Float(piece.end - piece.start) / Float(sampleRate)
        guard let last = segments.last(where: { $0.start < cut }) else { return nil }
        let alone = closesAlone(last, among: segments, options: options)
        guard let spoken = alone ? last.end : spokenEnd(of: last, options: options) else { return nil }
        let start = piece.start + max(0, Int(spoken * Float(sampleRate)))
        guard piece.end - start >= Int(SkippedOpeningRescue.minimumOpening * Float(sampleRate)),
              BlankFallbackRescue.hasSpeech(samples, in: start..<piece.end, floor: nil, sampleRate: sampleRate)
        else { return nil }
        guard (isSignOff(last) && !alone) || PitchedVoice.holdsVoice(samples[start..<piece.end], sampleRate: Double(sampleRate))
        else { return nil }
        return Piece(start: start, end: piece.end, heardTo: piece.heardTo)
    }

    /// A greedy sign-off written alone in its window leaves WhisperKit no pair of timestamps to seek to, so it moves on a
    /// whole window and never decodes the rest of it. Under a memo's far voice the window opened on "Grazie." and the 14 s
    /// of talk after it were lost.
    static func closesAlone(_ line: TranscriptionSegment, among segments: [TranscriptionSegment], options: DecodingOptions) -> Bool {
        line.temperature <= options.temperature && isSignOff(line) && !isStretched(line)
            && !segments.contains { $0.seek == line.seek && $0 != line }
    }

    /// Sign-offs a rest after `closesAlone` isn't let open with: decoded alone, such a rest came back as "Grazie." in every
    /// case, the far voice taken for silence again; held back, the same greedy decode wrote the talk.
    static let heldBackSignOffs = [" Grazie", " grazie", " Thank", " thank", " Gracias", " gracias"]

    /// The first token of each of `heldBackSignOffs`.
    static func signOffOpenings(_ tokenizer: (any WhisperTokenizer)?) -> [Int] {
        guard let tokenizer else { return [] }
        let words = heldBackSignOffs.compactMap { text in
            tokenizer.encode(text: text).first { $0 < tokenizer.specialTokens.specialTokenBegin }
        }
        return Array(Set(words)).sorted()
    }

    static func isSignOff(_ segment: TranscriptionSegment) -> Bool {
        ClosingHallucinations.stockLines.contains(SilentRepetitions.normalized(segment.text))
    }

    /// Where a line that may have closed its piece early was done: a retried sign-off's own end, or for a greedy sign-off or
    /// short line stretched over the window, the spoken length `PaddedSegmentSpan` gives it; nil for a greedy sign-off that
    /// says where it ends, whose rest comes back as the same sign-off, and for a line of punctuation, which
    /// `BlankFallbackRescue` decodes again.
    static func spokenEnd(of line: TranscriptionSegment, options: DecodingOptions) -> Float? {
        let signOff = isSignOff(line)
        if line.temperature > options.temperature { return signOff ? line.end : nil }
        let short = PaddedSegmentSpan.isPadding(line.text) && !SpokenText.normalized(line.text).isEmpty
        guard isStretched(line), signOff || short else { return nil }
        return line.start + Float(PaddedSegmentSpan.assumedSpokenSpan)
    }

    static func isStretched(_ segment: TranscriptionSegment) -> Bool {
        Double(segment.end - segment.start) > PaddedSegmentSpan.longestUnpaddedSpan
    }

    /// Whether voice sits under the spoken length `PaddedSegmentSpan` gives a line of `piece`.
    static func isVoiced(_ segment: TranscriptionSegment, of piece: Piece, in samples: [Float], sampleRate: Int = WhisperKit.sampleRate) -> Bool {
        let lower = min(piece.end, piece.start + max(0, Int(segment.start * Float(sampleRate))))
        let upper = min(piece.end, lower + Int(PaddedSegmentSpan.assumedSpokenSpan * Double(sampleRate)))
        return upper > lower && BlankFallbackRescue.hasSpeech(samples, in: lower..<upper, floor: nil, sampleRate: sampleRate)
    }

    /// A greedy sign-off a piece closed on, stretched over voice after its first seconds, stood in for that talk, which
    /// `rest` decodes: it has no time of its own and `ClosingHallucinations` drops it. A rest's own is dropped too, its
    /// talk left as heard.
    static func givingWayToTheirTalk(
        _ parts: [(Piece, Result<[TranscriptionResult], any Error>)], in samples: [Float], options: DecodingOptions
    ) {
        for (piece, result) in parts {
            guard case .success(let decoded) = result else { continue }
            let cut = Float(piece.end - piece.start) / Float(WhisperKit.sampleRate)
            let lines = decoded.flatMap(\.segments)
            guard let last = lines.last(where: { $0.start < cut }), isSignOff(last), last.temperature <= options.temperature,
                  isStretched(last), rest(of: piece, after: lines, in: samples, options: options) != nil else { continue }
            for outcome in decoded {
                outcome.segments = outcome.segments.map { segment in
                    guard segment == last else { return segment }
                    var unplaced = segment
                    unplaced.end = segment.start
                    return unplaced
                }
            }
        }
    }

    /// WhisperKit drops a line whose words its alignment places nowhere, but only in a run that asks for word timings;
    /// any other run keeps it on the span of the timestamps around it, which is how AMI ES2004d kept three "Thank you."s
    /// made up over silence, each running into the next line. A greedy decode gives the same tokens again, so a sign-off
    /// from a greedy window that `timed`, the window decoded again with word timings, doesn't write over the same stretch
    /// had no word placed: it gets no duration, which `ClosingHallucinations` reads as a line nobody said.
    static func placingSignOffs(_ segments: [TranscriptionSegment], from timed: [TranscriptionSegment], options: DecodingOptions)
        -> [TranscriptionSegment] {
        let heard = timed.filter(isSignOff)
        return segments.map { segment in
            let key = SilentRepetitions.normalized(segment.text)
            guard isSignOff(segment), segment.temperature <= options.temperature, !heard.contains(where: {
                SilentRepetitions.normalized($0.text) == key && $0.end >= segment.start && $0.start <= segment.end
            }) else { return segment }
            var unplaced = segment
            unplaced.end = segment.start
            return unplaced
        }
    }

    /// WhisperKit's VAD chunking as `chunks` moves it, with each chunk cut in a noisy pause decoded as `pieces` says. Nil
    /// when WhisperKit's own run of a recording too short to chunk returns nothing.
    static func transcribe(
        _ samples: [Float],
        options: DecodingOptions,
        kit: WhisperKit,
        signOffs: (@Sendable (Double) -> Void)? = nil,
        tracking: PieceProgress? = nil,
        lost: LostAudio? = nil
    ) async -> [TranscriptionResult]? {
        let window = kit.featureExtractor.windowSamples ?? Constants.defaultWindowSamples
        guard samples.count > window, options.chunkingStrategy == .vad else {
            return await kit.transcribe(audioArrays: [samples], decodeOptions: options, callback: nil).first ?? nil
        }
        let cut = Self.chunks(samples, window: window, vad: kit.voiceActivityDetector ?? EnergyVAD())
        let pieces = Self.pieces(cut.chunks, in: samples, moved: cut.moved)
        return await transcribe(samples, options: options, kit: kit, pieces: pieces, signOffs: signOffs, tracking: tracking, lost: lost)
    }

    /// The pieces decoded, the rests and sign-offs seen to, and each piece's lines kept to its own side of its cut.
    /// `signOffs` hears how far the sign-off pass has got. WhisperKit hands back a failed decode as a result and goes on: `lost` gathers
    /// the audio of those, whose words are missing.
    static func transcribe(
        _ samples: [Float],
        options: DecodingOptions,
        kit: WhisperKit,
        pieces: [Piece],
        signOffs: (@Sendable (Double) -> Void)? = nil,
        tracking: PieceProgress? = nil,
        lost: LostAudio? = nil
    ) async -> [TranscriptionResult] {
        var pieces = pieces
        tracking?.plan(pieces)
        var results = await decode(pieces, of: samples, options: options, kit: kit, tracking: tracking)
        tracking?.finishFirstPass()
        let late = pieces.indices.filter { index in
            guard pieces[index].heardTo > pieces[index].end, case .success(let decoded) = results[index] else { return false }
            return opensLate(decoded.flatMap(\.segments)) && !holdsNoVoice(pieces[index], in: samples)
        }
        if !late.isEmpty, !Task.isCancelled {
            ParolaLog.info(.engineWhisperKit, "decoded chunks again that opened past their speech", [.count: .int(late.count)])
            let shorter = late.map { Piece(start: pieces[$0].start, end: pieces[$0].end, heardTo: pieces[$0].end) }
            for (index, (piece, result)) in zip(late, zip(shorter, await decode(shorter, of: samples, options: options, kit: kit))) {
                // One that fails leaves what the first decode heard.
                guard case .success = result else { continue }
                pieces[index] = piece
                results[index] = result
            }
        }
        let rests = await decodedRests(
            of: pieces, results: results, in: samples, options: options, kit: kit, heldBack: signOffOpenings(kit.tokenizer)
        )
        if !Task.isCancelled { note(Array(zip(pieces, results)) + rests.values, in: lost) }
        givingWayToTheirTalk(Array(zip(pieces, results)) + rests.values, in: samples, options: options)
        if !options.wordTimestamps {
            await placeSignOffs(of: pieces, results: results, in: samples, options: options, kit: kit, progress: signOffs)
        }
        var outcomes: [TranscriptionResult] = []
        for (index, (piece, result)) in zip(pieces, results).enumerated() {
            let opening = index + 1 < results.count ? Self.opening(of: results[index + 1]) : []
            for (part, result) in [(piece, result)] + (rests[index].map { [$0] } ?? []) {
                guard case .success(let decoded) = result else { continue }
                for outcome in decoded {
                    outcome.seekTime = Float(part.start) / Float(WhisperKit.sampleRate)
                    outcome.segments = kept(outcome.segments, of: part, keepsWords: options.wordTimestamps, opening: opening)
                    outcomes.append(outcome)
                }
            }
        }
        return outcomes
    }

    /// The audio of the parts that failed, one place for parts that follow each other.
    private static func note(_ parts: [(Piece, Result<[TranscriptionResult], any Error>)], in lost: LostAudio?) {
        var failed: [Range<Int>] = []
        for (piece, result) in parts.sorted(by: { $0.0.start < $1.0.start }) {
            guard case .failure(let error) = result else { continue }
            ParolaLog.error(.engineWhisperKit, "a chunk failed to decode, so its words are missing", [
                .offset: .seconds(Double(piece.start) / Double(WhisperKit.sampleRate)),
                .audioSeconds: .seconds(Double(piece.end - piece.start) / Double(WhisperKit.sampleRate)), .error: .error(error),
            ])
            if let last = failed.last, last.upperBound >= piece.start {
                failed[failed.count - 1] = last.lowerBound..<max(last.upperBound, piece.end)
            } else {
                failed.append(piece.start..<piece.end)
            }
        }
        for stretch in failed { lost?.add(seconds: Double(stretch.count) / Double(WhisperKit.sampleRate)) }
    }

    /// The rest of each piece closed early on a sign-off, decoded, by the piece's index. A rest after a sign-off alone in
    /// its window is decoded greedily with `heldBack`, the tokens sign-offs open with, suppressed, and keeps only lines
    /// Whisper is sure of that aren't sign-offs, with any repeats folded.
    static func decodedRests(
        of pieces: [Piece],
        results: [Result<[TranscriptionResult], any Error>],
        in samples: [Float],
        options: DecodingOptions,
        kit: WhisperKit,
        heldBack: [Int] = []
    ) async -> [Int: (Piece, Result<[TranscriptionResult], any Error>)] {
        let rests = zip(pieces, results).enumerated().compactMap { index, pair -> (index: Int, piece: Piece, alone: Bool)? in
            guard case .success(let decoded) = pair.1 else { return nil }
            let lines = decoded.flatMap(\.segments)
            guard let rest = rest(of: pair.0, after: lines, in: samples, options: options) else { return nil }
            let cut = Float(pair.0.end - pair.0.start) / Float(WhisperKit.sampleRate)
            let alone = lines.last { $0.start < cut }.map { closesAlone($0, among: lines, options: options) } ?? false
            return (index, rest, alone)
        }
        guard !rests.isEmpty, !Task.isCancelled else { return [:] }
        ParolaLog.info(.engineWhisperKit, "decoded the rest of chunks closed early", [.count: .int(rests.count)])
        let plain = rests.filter { !$0.alone }, alone = rests.filter(\.alone)
        var held = options
        held.temperatureFallbackCount = 0
        held.suppressTokens += heldBack
        let decoded = zip(plain, await decode(plain.map(\.piece), of: samples, options: options, kit: kit)).map { ($0, $1) }
            + zip(alone, await decode(alone.map(\.piece), of: samples, options: held, kit: kit)).map { rest, result in
                (rest, result.map { sureTalk($0, options: options) })
            }
        return Dictionary(uniqueKeysWithValues: decoded.map { ($0.index, ($0.piece, $1)) })
    }

    /// The lines of a held-back decode Whisper is sure of, neither unsure nor looping, that say something other than a sign-off.
    /// A decode left with short replies alone fell back on them over a voice it couldn't follow, and adds nothing.
    static func sureTalk(_ decoded: [TranscriptionResult], options: DecodingOptions) -> [TranscriptionResult] {
        for outcome in heardAsSilence(decoded, options: options) {
            outcome.segments = RepetitionLoop.collapsed(outcome.segments.filter {
                !SpokenText.normalized($0.text).isEmpty && !isSignOff($0)
            })
        }
        if decoded.allSatisfy({ $0.segments.allSatisfy { PaddedSegmentSpan.isPadding($0.text) } }) {
            for outcome in decoded { outcome.segments = [] }
        }
        return decoded
    }

    /// Seconds: a line Whisper timed by its own timestamps this long, with fewer words than seconds, runs over a pause.
    static let sparseLineSeconds: Float = 8
    /// Seconds a line the decode with word timings wrote may reach past the line it places.
    static let placingReach: Float = 0.5

    /// A line of punctuation alone isn't one: `BlankFallbackRescue` decodes its whole span again for the talk under it.
    static func isSparse(_ segment: TranscriptionSegment) -> Bool {
        let span = segment.end - segment.start
        let words = SpokenText.normalized(segment.text).split(whereSeparator: \.isWhitespace).count
        return span >= sparseLineSeconds && words > 0 && Float(words) < span
    }

    /// A greedy line spread thin over a pause takes the span its words were placed over in `timed`, its window decoded again
    /// with word timings, where that decode wrote the same line within the line's own span. Whisper starts a line where
    /// the one before it ended, so a few words after a long pause were shown, and played from a click, over the pause.
    /// A line the decode wrote otherwise keeps its times, and no line grows.
    static func placingSparseLines(_ segments: [TranscriptionSegment], from timed: [TranscriptionSegment], options: DecodingOptions)
        -> [TranscriptionSegment] {
        segments.map { segment in
            guard segment.temperature <= options.temperature, !isSignOff(segment), isSparse(segment) else { return segment }
            let key = SilentRepetitions.normalized(segment.text)
            guard let placed = timed.first(where: {
                SilentRepetitions.normalized($0.text) == key && $0.end > $0.start
                    && $0.start >= segment.start - placingReach && $0.end <= segment.end + placingReach
            }) else { return segment }
            var moved = segment
            moved.start = min(max(segment.start, placed.start), segment.end)
            moved.end = max(moved.start, min(segment.end, placed.end))
            return moved
        }
    }

    /// Each window a piece decoded without word timings wrote a sign-off or a sparse line in is decoded again with them,
    /// from where that window started to the piece's cut, so its first window is the one the line came from, for
    /// `placingSignOffs` and `placingSparseLines`. A sign-off stretched over silence is left to `ClosingHallucinations`,
    /// which weighs it over the spoken length `PaddedSegmentSpan` gives it: a lesson's 3.6 h wrote 56 sign-offs in 54
    /// windows, 33 of them stretched over silence.
    static func placeSignOffs(
        of pieces: [Piece],
        results: [Result<[TranscriptionResult], any Error>],
        in samples: [Float],
        options: DecodingOptions,
        kit: WhisperKit,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async {
        let windows = pieces.indices.flatMap { index -> [(index: Int, seek: Int)] in
            guard pieces[index].heardTo == pieces[index].end, case .success(let decoded) = results[index] else { return [] }
            let placing = decoded.flatMap(\.segments).filter {
                $0.temperature <= options.temperature && $0.end > $0.start && (isSignOff($0)
                    ? !isStretched($0) || isVoiced($0, of: pieces[index], in: samples)
                    : isSparse($0))
            }
            return Set(placing.map(\.seek)).filter { $0 >= 0 && $0 < pieces[index].end - pieces[index].start }.sorted()
                .map { (index, $0) }
        }
        guard !windows.isEmpty, !Task.isCancelled else { return }
        var timed = options
        timed.wordTimestamps = true
        progress?(0)
        let heard = await decode(windows.map { window in
            let piece = pieces[window.index]
            return Piece(start: piece.start + window.seek, end: piece.end, heardTo: piece.end)
        }, of: samples, options: timed, kit: kit, progress: progress)
        var lines: [Int: [TranscriptionSegment]] = [:]
        for (window, result) in zip(windows, heard) {
            guard case .success(let decoded) = result else { continue }
            let seconds = Float(window.seek) / Float(WhisperKit.sampleRate)
            lines[window.index, default: []] += decoded.flatMap(\.segments).map { segment in
                var shifted = segment
                shifted.start += seconds
                shifted.end += seconds
                return shifted
            }
        }
        for (index, timedLines) in lines {
            guard case .success(let decoded) = results[index] else { continue }
            for outcome in decoded {
                outcome.segments = placingSparseLines(
                    placingSignOffs(outcome.segments, from: timedLines, options: options), from: timedLines, options: options
                )
            }
        }
        ParolaLog.info(.engineWhisperKit, "decoded windows again for their words", [.count: .int(windows.count)])
    }

    /// The first words a chunk's decode wrote, as many as `seam` reads.
    static func opening(of result: Result<[TranscriptionResult], any Error>) -> [String] {
        guard case .success(let decoded) = result else { return [] }
        let words = decoded.lazy.flatMap(\.segments).flatMap { $0.text.split(whereSeparator: \.isWhitespace) }
        return Array(words.lazy.map(String.init).filter { !seamKey($0).isEmpty }.prefix(seamLead + 2))
    }

    /// Chunks in the first turn of a run someone watches: its first lines come in seconds, where a full turn holds them back until all of it is done.
    static let watchedOpening = 1

    static func decode(
        _ pieces: [Piece],
        of samples: [Float],
        options: DecodingOptions,
        kit: WhisperKit,
        progress: (@Sendable (Double) -> Void)? = nil,
        tracking: PieceProgress? = nil
    ) async -> [Result<[TranscriptionResult], any Error>] {
        // WhisperKit 1.0 hands each batch's arrays `decodeOptionsArray[audioIndex]`, the first batch's options, so each call is one batch.
        let size = options.concurrentWorkerCount > 0 ? options.concurrentWorkerCount : max(1, pieces.count)
        let done = OSAllocatedUnfairLock(initialState: 0)
        // WhisperKit predates Sendable; each turn runs after the one before it ends.
        nonisolated(unsafe) let decoder = kit
        let special = kit.tokenizer?.specialTokens
        let stops = stoppingLoops(options, wordsBelow: special?.specialTokenBegin, after: special?.startOfTranscriptToken)
        return await CallYield.shared.paced(count: pieces.count, size: size, opening: tracking == nil ? nil : watchedOpening) { turn in
            let batch = pieces[turn]
            let voiceless = batch.map { Self.holdsNoVoice($0, in: samples) }
            let results = await decoder.transcribeWithOptions(
                audioArrays: batch.map { Array(samples[$0.start..<$0.heardTo]) },
                decodeOptionsArray: zip(batch, voiceless).map { Self.options(options, for: $0, voiceless: $1) },
                seekOffsets: batch.map(\.start),
                callback: stops
            ).enumerated().map { index, result in
                voiceless[index] ? result.map { Self.heardAsSilence($0, options: options) } : result
            }
            let decoded = done.withLock { $0 += results.count; return $0 }
            progress?(Double(decoded) / Double(pieces.count))
            tracking?.piecesDecoded(turn)
            return results
        }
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

