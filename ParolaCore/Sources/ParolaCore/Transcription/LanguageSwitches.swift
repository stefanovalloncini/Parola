import Foundation
import NaturalLanguage
import os
@preconcurrency import WhisperKit

/// One probe pins a whole file to one language, and Whisper handed the wrong language token translates into it, or
/// writes the other language without case or punctuation. Lines that read as another language are the cheap evidence;
/// when their audio agrees, the lines around them are heard for their language and the stretches in another one are
/// decoded again in it.
enum LanguageSwitches {
    /// Language probabilities of a stretch of audio, keyed by Whisper's language code.
    typealias Detect = @Sendable ([Float]) async throws -> [String: Double]
    typealias Decode = BlankFallbackRescue.Decode
    /// How far a file's check has got, from 0 to 1. Its first call says the check is hearing audio.
    typealias Progress = @Sendable (Double) -> Void

    /// Shorter text reads as anything to the recognizer.
    static let minimumGuessLetters = 24
    static let minimumGuessWords = 4
    static let textCertainty = 0.9
    /// Language ID on less audio than this is a coin toss.
    static let minimumDetectSeconds = 1.0
    static let audioCertainty = 0.5
    /// With no text to go on, a line is taken for another language only on a clear hearing.
    static let switchCertainty = 0.7
    /// A window heard as the pinned language below this may hold a turn in another.
    static let windowCertainty = 0.9
    /// A language a doubtful window gave this much is one its lines are heard for.
    static let windowRunnerUp = 0.03
    static let minimumWindowWords = 3
    /// The languages the person reads, from macOS's preferred languages. A turn with nothing in its text to show its
    /// language is only taken for one of these: over noise Whisper hears languages nobody speaks (cafe noise as Arabic).
    static var spokenLanguages: Set<String> {
        Set(PreferredLanguages.preferred.compactMap { Locale(identifier: $0).language.languageCode?.identifier })
    }
    /// A line's times can stop a second short of its speech; more voice than this between two lines is speech the
    /// decode skipped.
    static let skippedVoice = 1.5
    /// Detects a check out of doubt spends on short turns, at most: a short line, or a line's opening, is where a window
    /// sure of its language translated or dropped a remark.
    static let shortTurnsOutOfDoubt = 2
    /// Fewer words than this per second of voice, over at least `sparseVoice` of it, is a line whose times cover speech it
    /// never wrote: live lines on the rig run 1.2 to 4 words a second, and an English decode that wrote "Sorry, can you
    /// say that again?" over 15 s of voice had dropped the Italian turn after it.
    static let sparseWordsPerSecond = 0.75
    static let sparseVoice = 3.0
    /// A line's times can start this late into its speech. A skipped stretch ends where that speech starts: decoded in
    /// another language with the line's first words, an English turn came out as the one word "Anything?".
    static let lateLineStart = 2.5
    /// Skipped stretches in the decode's own language one check decodes again, at most.
    static let skippedOwnTurns = 2
    /// How far a stretch decoded again reaches into the pause either side of it.
    static let pauseReach = 1.0
    /// One decode window, so a stretch decoded again keeps its own context.
    static let longestStretch = 28.0
    /// A file switches language around the turns heard in another one: a line further than this from every such turn
    /// is left as decoded. About one decode window, so the turns of a conversation in two languages reach each other.
    static let switchReach = 30.0

    /// A window a live decode already heard, in the seconds of the audio a check reads.
    struct HeardWindow: Sendable, Equatable {
        var start: Double
        var end: Double
        var probabilities: [String: Double]

        /// The window's samples, when it lies within `count` of them.
        func samples(within count: Int, sampleRate: Int) -> Range<Int>? {
            let lower = Int((start * Double(sampleRate)).rounded()), upper = Int((end * Double(sampleRate)).rounded())
            return lower >= 0 && upper <= count && lower < upper ? lower..<upper : nil
        }
    }

    /// `windows` are the languages each decoded window was heard in, for the short turns nothing in the text gives away.
    /// `progress` hears from a check only once it starts hearing audio, and then up to 1, however the check ends.
    static func redecoded(
        _ segments: [TranscriptionSegment],
        in samples: [Float],
        pinned: String,
        windows: [WindowLanguages.Heard] = [],
        speaks: Set<String> = spokenLanguages,
        options: DecodingOptions,
        sampleRate: Int = WhisperKit.sampleRate,
        progress: Progress? = nil,
        detect: Detect,
        decode: Decode
    ) async throws -> [TranscriptionSegment] {
        var meter = CheckMeter(report: progress)
        let out = try await checked(
            segments, in: samples, pinned: pinned, windows: windows, speaks: speaks, options: options, sampleRate: sampleRate,
            meter: &meter, detect: detect, decode: decode
        )
        meter.finish()
        return out
    }

    private static func checked(
        _ segments: [TranscriptionSegment],
        in samples: [Float],
        pinned: String,
        windows: [WindowLanguages.Heard],
        speaks: Set<String>,
        options: DecodingOptions,
        sampleRate: Int,
        meter: inout CheckMeter,
        detect: Detect,
        decode: Decode
    ) async throws -> [TranscriptionSegment] {
        let readAs = segments.map { textLanguage(of: $0.text) }
        let others = Set(readAs.compactMap { $0 }).subtracting([pinned])
        let read = segments.indices.filter { readAs[$0].map(others.contains) == true }
        guard !others.isEmpty else {
            return try await heardInWindows(
                segments, in: samples, pinned: pinned, windows: windows, speaks: speaks, options: options,
                sampleRate: sampleRate, meter: &meter, detect: detect, decode: decode
            )
        }
        let candidates = others.union([pinned])

        meter.start(walking: read.count + segments.count)
        var heard: [String?] = Array(repeating: nil, count: segments.count)
        for index in read {
            heard[index] = try await language(of: segments[index], in: samples, among: candidates, sampleRate: sampleRate, detect: detect)
            meter.walked()
        }
        guard heard.contains(where: { $0.map(others.contains) == true }) else {
            ParolaLog.debug(
                .engineWhisperKit, "lines read as another language over audio in the pinned one",
                [.count: .int(heard.count(where: { $0 != nil }))]
            )
            return try await heardInWindows(
                segments, in: samples, pinned: pinned, windows: windows, speaks: speaks, options: options,
                sampleRate: sampleRate, meter: &meter, detect: detect, decode: decode
            )
        }
        let reached = try await reaching(
            segments, heardFirst: read, switched: { heard[$0].map(others.contains) == true }, meter: &meter
        ) { index in
            heard[index] = try await language(of: segments[index], in: samples, among: candidates, sampleRate: sampleRate, detect: detect)
        }

        let out = try await decodedAgain(
            segments, heard: filled(zip(heard, reached).map { $1 ? $0 : pinned }, default: pinned), decodedAs: pinned,
            in: samples, options: options, sampleRate: sampleRate, weighsOwnDecode: true, progress: { meter.decoded($0) },
            decode: decode
        )
        ParolaLog.info(
            .engineWhisperKit, "decoded the stretches in another language again",
            [.count: .int(others.count), .analyzed: .int(reached.count(where: { $0 }))]
        )
        return out
    }

    /// Walks the lines in order and hears each one that `seeds` picks out or that lies within `switchReach` of speech of
    /// a line `switched` says was heard in another language, before or after it, so turns heard reach on to the lines
    /// around them. Pauses between lines don't count. `heardFirst` were heard already. Which lines it reached, those
    /// included.
    private static func reaching(
        _ segments: [TranscriptionSegment],
        heardFirst: [Int] = [],
        seeds: (Int) -> Bool = { _ in false },
        switched: (Int) -> Bool,
        meter: inout CheckMeter,
        hear: (Int) async throws -> Void
    ) async throws -> [Bool] {
        func spoken(_ index: Int) -> Double { Double(max(0, segments[index].end - segments[index].start)) }
        var reached = Array(repeating: false, count: segments.count)
        for index in heardFirst { reached[index] = true }
        var reachLeft = -Double.infinity
        for index in segments.indices {
            if !reached[index], seeds(index) || reachLeft >= 0 {
                reached[index] = true
                try await hear(index)
            }
            guard switched(index) else {
                reachLeft -= spoken(index)
                meter.walked()
                continue
            }
            reachLeft = switchReach
            var reachedBack = 0.0
            var back = index - 1
            while back >= 0, reachedBack <= switchReach {
                if reached[back] {
                    // Its own turn already reached back from it.
                    if switched(back) { break }
                } else {
                    reached[back] = true
                    try await hear(back)
                }
                reachedBack = switched(back) ? 0 : reachedBack + spoken(back)
                back -= 1
            }
            meter.walked()
        }
        return reached
    }

    /// How far a file's check has got: hearing walks the lines once, plus the lines read as another language heard
    /// first, and the decodes in another language after it take the last tenth. A check that started ends at 1.
    private struct CheckMeter {
        static let hearingShare = 0.9
        private let report: Progress?
        private var lines = 1
        private var walkedLines = 0
        private var hasStarted = false
        private var reported = 0.0

        init(report: Progress?) {
            self.report = report
        }

        /// The first start counts the lines; a later one, from the windows after the text, walks on from there.
        mutating func start(walking lines: Int) {
            guard !hasStarted else { return }
            hasStarted = true
            self.lines = max(1, lines)
            say(0)
        }

        mutating func walked() {
            guard hasStarted else { return }
            walkedLines += 1
            say(Self.hearingShare * Double(min(walkedLines, lines)) / Double(lines))
        }

        mutating func decoded(_ fraction: Double) {
            guard hasStarted else { return }
            say(Self.hearingShare + (1 - Self.hearingShare) * min(1, max(0, fraction)))
        }

        mutating func finish() {
            guard hasStarted, reported < 1 else { return }
            say(1)
        }

        private mutating func say(_ fraction: Double) {
            reported = fraction
            report?(fraction)
        }
    }

    /// A short turn in another language comes out translated into the pinned one, so its text gives nothing away; the
    /// window it was decoded in does, as Whisper hears each window's language from the audio it already encoded. The
    /// lines of a window heard as another language, or not clearly as the pinned one, are heard one by one, and those
    /// heard clearly in another language are decoded again in it. Around a line that was, a line from a window sure of
    /// its language can still have dropped a short turn at a pause: that side is heard too.
    private static func heardInWindows(
        _ segments: [TranscriptionSegment],
        in samples: [Float],
        pinned: String,
        windows: [WindowLanguages.Heard],
        speaks: Set<String>,
        options: DecodingOptions,
        sampleRate: Int,
        meter: inout CheckMeter,
        detect: Detect,
        decode: Decode
    ) async throws -> [TranscriptionSegment] {
        guard let inFile = doubtful(windows, decodedAs: pinned, speaks: speaks) else { return segments }
        meter.start(walking: segments.count)
        let decodedIn: [WindowDoubt?] = segments.map { line in
            let text = line.text.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, let window = windows.last(where: { $0.text.contains(text) }) else { return nil }
            return doubtful([window], decodedAs: pinned, speaks: speaks).map { .among($0) } ?? .sure
        }
        var heard = Hearing(count: segments.count)
        var switched = Array(repeating: false, count: segments.count)
        let budget = WindowBudget(seconds: Double(samples.count) / Double(sampleRate))
        let detects = OSAllocatedUnfairLock(initialState: 0)
        let reached = try await reaching(
            segments, seeds: { decodedIn[$0]?.isInDoubt == true }, switched: { switched[$0] }, meter: &meter
        ) { index in
            let allowed = budget.allowed(by: Double(segments[index].start))
            guard detects.withLock({ budget.affords($0, allowed) }) else { return }
            let counted: Detect = { samples in
                let affords = detects.withLock { spent in
                    guard budget.affords(spent, allowed) else { return false }
                    spent += 1
                    return true
                }
                guard affords else { throw WindowBudget.Spent() }
                return try await detect(samples)
            }
            switch decodedIn[index] {
            case .among(let candidates):
                try await heard.hear(segments[index], at: index, in: samples, among: candidates, sampleRate: sampleRate, detect: counted)
                switched[index] = heard.turns[index] != nil || heard.languages[index].map { $0 != pinned } == true
            case .sure:
                try await heard.hearShortTurn(
                    segments[index], at: index, decodedAs: pinned, in: samples, among: inFile, sampleRate: sampleRate, detect: counted
                )
            case nil:
                break
            }
        }
        guard heard.switches(from: pinned) else { return segments }
        ParolaLog.info(
            .engineWhisperKit, "heard short turns in another language",
            [
                .count: .int(heard.languages.count(where: { $0 != nil && $0 != pinned }) + heard.turns.count),
                .analyzed: .int(reached.count(where: { $0 })),
            ]
        )
        return try await decodedAgain(
            segments, heard: heard.languages.map { $0 ?? pinned }, turns: heard.turns, decodedAs: pinned, in: samples,
            options: options, sampleRate: sampleRate, weighsOwnDecode: true, progress: { meter.decoded($0) }, decode: decode
        )
    }

    /// The window check's detects, paced over the file: a few at once, then the rest of the file's budget as the walk gets
    /// through its audio, so a file in doubt throughout (babble, a café) is heard all along and costs 20 to 40 s an hour.
    struct WindowBudget {
        static let burst = 3.0
        static let atLeast = 12.0
        static let perHour = 30.0

        /// A part of a line the budget can't pay for reads as one too short to hear.
        struct Spent: Error {}

        let total: Double
        let seconds: Double

        init(seconds: Double) {
            self.seconds = max(1, seconds)
            total = Self.atLeast + Self.perHour * max(0, seconds) / 3600
        }

        /// How many detects the check may have made by `position` seconds into the file.
        func allowed(by position: Double) -> Double {
            min(total, Self.burst + (total - Self.burst) * min(1, max(0, position) / seconds))
        }

        func affords(_ spent: Int, _ allowed: Double) -> Bool {
            Double(spent + 1) <= allowed
        }
    }

    /// What the window a line was decoded in made of its language: sure of it, or in doubt among these.
    private enum WindowDoubt {
        case sure
        case among(Set<String>)

        var isInDoubt: Bool {
            if case .among = self { true } else { false }
        }
    }

    /// Whether a window was heard as another language, or not clearly enough as the pinned one. A window that came out
    /// as a word or two is mostly silence, which Whisper hears as anything ("Grazie." over an Italian pause reads en 0.21).
    static func doubts(_ window: WindowLanguages.Heard, pinned: String) -> Bool {
        guard window.text.split(whereSeparator: \.isWhitespace).count >= minimumWindowWords else { return false }
        return window.language != pinned || (window.probabilities[pinned] ?? 0) < windowCertainty
    }

    /// The languages to hear lines among when windows decoded as `decodedAs` leave it in doubt, of those the person
    /// `speaks`; nil when none does.
    static func doubtful(
        _ windows: [WindowLanguages.Heard], decodedAs: String, speaks: Set<String> = spokenLanguages
    ) -> Set<String>? {
        let languages = windows.filter { doubts($0, pinned: decodedAs) }
            .flatMap { $0.probabilities.filter { $0.value >= windowRunnerUp }.keys }
            .filter(speaks.contains)
        let candidates = Set(languages).union([decodedAs])
        return candidates.count > 1 ? candidates : nil
    }

    /// A live decode writes everything it holds in one language, and its window often holds the end of one turn and
    /// the start of the next, so a line can be a translation with nothing in its text to show it. When the decode's
    /// window leaves its language in doubt, the lines it is about to print are heard for theirs, and a run heard in
    /// another is decoded again in it. Without `hearsLines`, only the turns the decode skipped are (`skippedTurns`).
    /// `bounds` are where the lines around them end and start, for the pause reach. `windows` are what the decodes
    /// since lines last printed heard, so audio one of them already heard isn't again.
    static func heard(
        _ lines: [TranscriptionSegment],
        in samples: [Float],
        decodedAs: String,
        among candidates: Set<String>,
        hearsLines: Bool = true,
        bounds: (before: Double?, after: Double?) = (nil, nil),
        windows: [HeardWindow] = [],
        options: DecodingOptions,
        sampleRate: Int = WhisperKit.sampleRate,
        detect: Detect,
        decode: Decode
    ) async throws -> [TranscriptionSegment] {
        let skipped = try await skippedTurns(
            between: lines, after: bounds.before, in: samples, decodedAs: decodedAs, among: candidates, windows: windows,
            options: options, sampleRate: sampleRate, detect: detect, decode: decode
        )
        var heard = Hearing(count: lines.count)
        let detects = OSAllocatedUnfairLock(initialState: 0)
        let counted: Detect = { samples in
            detects.withLock { $0 += 1 }
            return try await detect(samples)
        }
        guard hearsLines else {
            var openings = 0
            for (index, line) in lines.enumerated() {
                if isSparse(line, in: samples, sampleRate: sampleRate) {
                    try await heard.hear(
                        line, at: index, in: samples, among: candidates,
                        over: reach(of: index..<index + 1, in: lines, bounds: bounds), windows: windows, sampleRate: sampleRate,
                        detect: counted
                    )
                } else if openings < shortTurnsOutOfDoubt {
                    let before = detects.withLock { $0 }
                    try await heard.hearOpening(
                        line, at: index, decodedAs: decodedAs, in: samples, among: candidates, sampleRate: sampleRate, detect: counted
                    )
                    openings += detects.withLock { $0 } - before
                }
            }
            guard heard.switches(from: decodedAs) else { return merged(lines, skipped) }
            ParolaLog.info(.engineWhisperKit, "heard a turn in a line out of doubt", [
                .count: .int(heard.turns.count + heard.languages.count { $0 != nil }), .analyzed: .int(detects.withLock { $0 }),
            ])
            let out = try await decodedAgain(
                lines, heard: heard.languages.map { $0 ?? decodedAs }, turns: heard.turns, decodedAs: decodedAs, in: samples,
                bounds: bounds, windows: windows, options: options, sampleRate: sampleRate, decode: decode
            )
            return merged(out, skipped)
        }
        for (index, line) in lines.enumerated() {
            let started = ContinuousClock.now
            let detectsBefore = detects.withLock { $0 }
            // Heard over the audio it would be decoded again over, so that decode reuses the detect's encoder pass.
            try await heard.hear(
                line, at: index, in: samples, among: candidates, over: reach(of: index..<index + 1, in: lines, bounds: bounds),
                windows: windows, sampleRate: sampleRate, detect: counted
            )
            StopTrace.ended(.heardLine, since: started, [
                .audioSeconds: .seconds(Double(line.end - line.start)),
                .language: .safe(LanguageToken(heard.languages[index] ?? "")), .count: .int(heard.turns[index]?.languages.count ?? 1),
                .analyzed: .int(detects.withLock { $0 } - detectsBefore),
            ])
        }
        guard heard.switches(from: decodedAs) else { return merged(lines, skipped) }
        let out = try await decodedAgain(
            lines, heard: filled(heard.languages, default: decodedAs), turns: heard.turns, decodedAs: decodedAs, in: samples,
            bounds: bounds, windows: windows, options: options, sampleRate: sampleRate, decode: decode
        )
        return merged(out, skipped)
    }

    private static func merged(_ lines: [TranscriptionSegment], _ skipped: [TranscriptionSegment]) -> [TranscriptionSegment] {
        guard !skipped.isEmpty else { return lines }
        return (lines + skipped).enumerated()
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }
            .map(\.element)
    }

    /// A window written in one language can skip a turn altogether, in another language or its own, leaving its voice
    /// between two lines with nothing written over it. Each stretch with more than `skippedVoice` of it, from a line's end
    /// (or `before`, where the last printed line ended) to the next line's start, is heard like a line, and its turns heard
    /// clearly are decoded in their language. A turn in the decode's own language is kept only when it writes none of the
    /// lines either side again (`repeats`), and a check decodes at most `skippedOwnTurns` of those. Voice after the last
    /// line is left to the next decode, which starts there.
    private static func skippedTurns(
        between lines: [TranscriptionSegment],
        after before: Double?,
        in samples: [Float],
        decodedAs: String,
        among candidates: Set<String>,
        windows: [HeardWindow],
        options: DecodingOptions,
        sampleRate: Int,
        detect: Detect,
        decode: Decode
    ) async throws -> [TranscriptionSegment] {
        let started = ContinuousClock.now
        var out: [TranscriptionSegment] = []
        var ownTurns = 0
        for (index, next) in lines.enumerated() {
            let last = index > 0
                ? (start: Double(lines[index - 1].start), end: Double(lines[index - 1].end)) : before.map { (start: $0, end: $0) }
            guard let last else { continue }
            let start = last.end
            let end = TurnChange.voiceRunning(
                into: Double(next.start), from: start, in: samples, longest: lateLineStart, sampleRate: sampleRate
            ) ?? Double(next.start)
            guard TurnChange.voicedSeconds(
                in: samples, from: start, to: end, against: last.start..<Double(next.end), sampleRate: sampleRate
            ) > skippedVoice else { continue }
            var heard = Hearing(count: 1)
            try await heard.hear(
                from: start, to: end, at: 0, in: samples, among: candidates, windows: windows, sampleRate: sampleRate, detect: detect
            )
            guard let turns = heard.turns[0] ?? heard.languages[0].map({ Turns(changes: [], languages: [$0]) }) else { continue }
            let cuts = [start] + turns.changes + [end]
            let around = lines[max(0, index - 1)...index]
            for (k, language) in turns.languages.enumerated() {
                let own = language == decodedAs
                guard !own || ownTurns < skippedOwnTurns,
                      let span = Self.samples(from: cuts[k], to: cuts[k + 1], sampleCount: samples.count, sampleRate: sampleRate)
                else { continue }
                if own { ownTurns += 1 }
                let over = sameSpeech(as: span, in: samples, among: windows, sampleRate: sampleRate)?
                    .samples(within: samples.count, sampleRate: sampleRate)
                guard let turn = try await decoded(samples, span, over: over, in: language, options: options, sampleRate: sampleRate, decode: decode),
                      !own || !repeats(turn, of: Array(around)) else { continue }
                out += turn
            }
        }
        if !out.isEmpty || ownTurns > 0 {
            ParolaLog.info(.engineWhisperKit, "decoded turns a decode skipped between its lines", [
                .count: .int(out.count), .analyzed: .int(ownTurns), .language: .safe(LanguageToken(decodedAs)),
                .elapsed: .duration(ContinuousClock.now - started),
            ])
        }
        return out
    }

    static func isSparse(_ line: TranscriptionSegment, in samples: [Float], sampleRate: Int) -> Bool {
        let start = Double(line.start), end = Double(line.end)
        let voiced = TurnChange.voicedSeconds(in: samples, from: start, to: end, against: start..<end, sampleRate: sampleRate)
        let words = line.text.split(whereSeparator: \.isWhitespace).count
        return voiced >= sparseVoice && Double(words) < sparseWordsPerSecond * voiced
    }

    /// A decode over voice its lines' times leave out can write their words again: a run of three of them, or all of a
    /// shorter turn.
    static func repeats(_ turn: [TranscriptionSegment], of lines: [TranscriptionSegment]) -> Bool {
        func words(_ segments: [TranscriptionSegment]) -> [String] {
            segments.flatMap { $0.text.split(whereSeparator: \.isWhitespace).map { WhisperChunks.seamKey(String($0)) } }
                .filter { !$0.isEmpty }
        }
        let spoken = words(turn), written = words(lines)
        let run = min(3, spoken.count)
        guard run > 0, written.count >= run else { return false }
        let runs = Set((0...written.count - run).map { written[$0..<$0 + run].joined(separator: " ") })
        return (0...spoken.count - run).contains { runs.contains(spoken[$0..<$0 + run].joined(separator: " ")) }
    }

    /// Each run of lines heard in another language than `decodedAs`, decoded again in it, and each line holding two
    /// turns decoded again as two, either side of its turn change; the rest as they came. Audio a live decode's window
    /// held the same speech as is decoded over that window's very samples, so the decode reuses its encoder pass. A turn
    /// whose decode in the other language writes a word of the line again (`writesAgain`) leaves the line as it was.
    /// With `weighsOwnDecode`, a decode in another language stands only when it reads at least as likely as the same audio
    /// decoded in `decodedAs` (`readsLikelier`).
    private static func decodedAgain(
        _ segments: [TranscriptionSegment],
        heard: [String],
        turns: [Int: Turns] = [:],
        decodedAs: String,
        in samples: [Float],
        bounds: (before: Double?, after: Double?) = (nil, nil),
        windows: [HeardWindow] = [],
        options: DecodingOptions,
        sampleRate: Int,
        weighsOwnDecode: Bool = false,
        progress: (Double) -> Void = { _ in },
        decode: Decode
    ) async throws -> [TranscriptionSegment] {
        func decoded(_ span: Range<Int>, in language: String) async throws -> [TranscriptionSegment]? {
            let over = sameSpeech(as: span, in: samples, among: windows, sampleRate: sampleRate)?
                .samples(within: samples.count, sampleRate: sampleRate)
            return try await Self.decoded(
                samples, span, over: over, in: language, options: options, sampleRate: sampleRate, decode: decode
            )
        }
        func stands(_ other: [TranscriptionSegment], over span: Range<Int>) async throws -> Bool {
            guard weighsOwnDecode, let own = try await decoded(span, in: decodedAs) else { return true }
            return readsLikelier(other, than: own)
        }
        var out: [TranscriptionSegment] = []
        for stretch in stretches(of: segments, heard: heard, turns: turns) {
            defer { progress(Double(stretch.range.upperBound) / Double(segments.count)) }
            let lines = Array(segments[stretch.range])
            guard let span = span(of: stretch.range, in: segments, bounds: bounds, sampleCount: samples.count, sampleRate: sampleRate)
            else {
                out += lines
                continue
            }
            let started = ContinuousClock.now
            let seconds = LogValue.seconds(Double(span.count) / Double(sampleRate))
            if let turn = turns[stretch.range.lowerBound] {
                defer { StopTrace.ended(.turnDecode, since: started, [.audioSeconds: seconds]) }
                let cuts = [span.lowerBound]
                    + turn.changes.map { min(span.upperBound, max(span.lowerBound, Int($0 * Double(sampleRate)))) }
                    + [span.upperBound]
                var parts: [(language: String, lines: [TranscriptionSegment])] = []
                for (k, language) in turn.languages.enumerated() {
                    guard let part = try await decoded(cuts[k]..<cuts[k + 1], in: language) else {
                        parts = []
                        break
                    }
                    parts.append((language, part))
                }
                let pinned = parts.filter { $0.language == decodedAs }.flatMap(\.lines)
                var keepsLine = parts.isEmpty
                    || parts.contains { $0.language != decodedAs && writesAgain($0.lines, of: lines, besides: pinned) }
                for (k, part) in parts.enumerated() where !keepsLine && part.language != decodedAs {
                    keepsLine = try await !stands(part.lines, over: cuts[k]..<cuts[k + 1])
                }
                out += keepsLine ? lines : parts.flatMap(\.lines)
                continue
            }
            guard stretch.language != decodedAs else {
                out += lines
                continue
            }
            defer { StopTrace.ended(.languageDecode, since: started, [.audioSeconds: seconds, .language: .safe(LanguageToken(stretch.language))]) }
            var again = try await decoded(span, in: stretch.language)
            if let other = again, try await !stands(other, over: span) { again = nil }
            out += again ?? lines
        }
        return out
    }

    /// Whisper hears English in an Italian accent as Italian, sure of it at 0.99: a lesson's "if you go to Settimo Milanese" came
    /// out "Il figurato settimo milanese". A turn in another language is dropped from the line or translated in it, so its
    /// decode shares a name or a loanword at most with what the line wrote for it, the line's words less those `pinned`, the
    /// turns decoded in the line's own language, wrote again. The same words heard again share two of them, or half.
    static func writesAgain(
        _ turn: [TranscriptionSegment], of lines: [TranscriptionSegment], besides pinned: [TranscriptionSegment] = []
    ) -> Bool {
        let written = contentWords(lines).subtracting(contentWords(pinned))
        let shared = contentWords(turn).intersection(written).count
        return shared >= 2 || (shared > 0 && 2 * shared >= written.count)
    }

    /// Whisper can hear the file's own language as another over a few seconds: a clearly spoken Italian sentence was heard
    /// as English, sure of it, and decoded in English it came out translated, the less likely of the two decodes of its audio.
    static func readsLikelier(_ other: [TranscriptionSegment], than own: [TranscriptionSegment]) -> Bool {
        likelihood(of: other) >= likelihood(of: own)
    }

    /// The decode's mean log-probability per token, over the lines that hold words.
    static func likelihood(of lines: [TranscriptionSegment]) -> Float {
        let said = lines.filter { !SpokenText.normalized($0.text).isEmpty }
        let tokens = said.map { Float(max(1, $0.tokens.count)) }
        let total = tokens.reduce(0, +)
        guard total > 0 else { return -.infinity }
        return zip(said, tokens).reduce(0) { $0 + $1.0.avgLogprob * $1.1 } / total
    }

    /// Words of four letters or more, as `WhisperChunks.seam` keys them.
    static func contentWords(_ segments: [TranscriptionSegment]) -> Set<String> {
        Set(segments.flatMap { $0.text.split(whereSeparator: \.isWhitespace).map { WhisperChunks.seamKey(String($0)) } }
            .filter { $0.count >= 4 })
    }

    /// A span decoded in `language`, its lines on the recording's clock; nil when the decode failed or wrote nothing.
    /// `over` is audio holding the same speech to decode in its place; the lines still end within the span.
    private static func decoded(
        _ samples: [Float],
        _ span: Range<Int>,
        over: Range<Int>? = nil,
        in language: String,
        options: DecodingOptions,
        sampleRate: Int,
        decode: Decode
    ) async throws -> [TranscriptionSegment]? {
        guard !span.isEmpty else { return nil }
        let read = over ?? span
        var spoken = options
        spoken.language = language
        spoken.detectLanguage = false
        spoken.clipTimestamps = []
        spoken.chunkingStrategy = nil
        let again: [TranscriptionSegment]
        do {
            again = try await decode(Array(samples[read]), spoken)
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            ParolaLog.error(.engineWhisperKit, "decoding a stretch in its own language failed", [.error: .error(error)])
            return nil
        }
        guard again.contains(where: { !SpokenText.normalized($0.text).isEmpty }) else { return nil }
        let spanStart = Float(span.lowerBound) / Float(sampleRate), spanEnd = Float(span.upperBound) / Float(sampleRate)
        return again.map {
            var line = BlankFallbackRescue.shifted($0, bySamples: read.lowerBound, sampleRate: sampleRate)
            line.end = min(line.end, spanEnd)
            line.start = min(max(line.start, spanStart), line.end)
            return line
        }
    }

    /// The language a line's text is written in, when it is long enough to tell.
    static func textLanguage(of text: String) -> String? {
        let letters = text.filter(\.isLetter).count
        guard letters >= minimumGuessLetters,
              text.split(whereSeparator: \.isWhitespace).count >= minimumGuessWords else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, probability) = recognizer.languageHypotheses(withMaximum: 1).first,
              probability >= textCertainty else { return nil }
        return String(language.rawValue.prefix(2))
    }

    private static func language(
        of segment: TranscriptionSegment,
        in samples: [Float],
        among candidates: Set<String>,
        certainty: Double = audioCertainty,
        sampleRate: Int,
        detect: Detect
    ) async throws -> String? {
        guard !SpokenText.normalized(segment.text).isEmpty else { return nil }
        return try await language(
            from: Double(segment.start), to: Double(segment.end), in: samples, among: candidates, certainty: certainty,
            sampleRate: sampleRate, detect: detect
        )
    }

    static func language(
        from start: Double,
        to end: Double,
        in samples: [Float],
        among candidates: Set<String>,
        certainty: Double,
        windows: [HeardWindow] = [],
        sampleRate: Int,
        detect: Detect
    ) async throws -> String? {
        best(
            of: try await probabilities(from: start, to: end, in: samples, windows: windows, sampleRate: sampleRate, detect: detect),
            among: candidates, certainty: certainty
        )
    }

    /// What a stretch is heard as, from a window that held the same speech when one did; nil when it is too short to hear.
    static func probabilities(
        from start: Double,
        to end: Double,
        in samples: [Float],
        windows: [HeardWindow] = [],
        sampleRate: Int,
        detect: Detect
    ) async throws -> [String: Double]? {
        guard end - start >= minimumDetectSeconds,
              let span = Self.samples(from: start, to: end, sampleCount: samples.count, sampleRate: sampleRate) else { return nil }
        if let window = sameSpeech(as: span, in: samples, among: windows, sampleRate: sampleRate) {
            return window.probabilities
        }
        do {
            return try await detect(Array(samples[span]))
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            return nil
        }
    }

    static func best(of probabilities: [String: Double]?, among candidates: Set<String>, certainty: Double) -> String? {
        guard let probabilities,
              let best = candidates.max(by: { (probabilities[$0] ?? 0, $1) < (probabilities[$1] ?? 0, $0) }),
              (probabilities[best] ?? 0) >= certainty else { return nil }
        return best
    }

    /// The latest window holding the same speech as `span`: what one holds and the other doesn't is as quiet as a pause.
    static func sameSpeech(
        as span: Range<Int>, in samples: [Float], among windows: [HeardWindow], sampleRate: Int
    ) -> HeardWindow? {
        guard !windows.isEmpty else { return nil }
        let frame = max(1, Int(TurnChange.frameSeconds * Double(sampleRate)))
        guard let speech = WhisperChunks.percentile(WhisperChunks.frameLevels(Array(samples[span]), frame: frame), 0.9)
        else { return nil }
        func quiet(_ from: Int, _ to: Int) -> Bool {
            let range = min(from, to)..<max(from, to)
            guard range.count >= frame else { return true }
            let levels = WhisperChunks.frameLevels(Array(samples[range]), frame: frame)
                + WhisperChunks.frameLevels(Array(samples[(range.upperBound - frame)..<range.upperBound]), frame: frame)
            return levels.allSatisfy { $0 < speech - TurnChange.pauseBelowSpeech }
        }
        return windows.last { window in
            guard let held = window.samples(within: samples.count, sampleRate: sampleRate) else { return false }
            return quiet(held.lowerBound, span.lowerBound) && quiet(span.upperBound, held.upperBound)
        }
    }

    /// A line too short to hear takes the language of the line before it, or after it at the start.
    static func filled(_ heard: [String?], default pinned: String) -> [String] {
        var out: [String] = []
        for language in heard {
            out.append(language ?? out.last ?? "")
        }
        let first = heard.compactMap { $0 }.first ?? pinned
        return out.map { $0.isEmpty ? first : $0 }
    }

    private struct Stretch {
        var range: Range<Int>
        var language: String
    }

    /// A line holding two turns is a stretch of its own.
    private static func stretches(of segments: [TranscriptionSegment], heard: [String], turns: [Int: Turns]) -> [Stretch] {
        var out: [Stretch] = []
        for index in segments.indices {
            if var last = out.last, last.language == heard[index], turns[index] == nil, turns[last.range.lowerBound] == nil,
               Double(segments[index].end - segments[last.range.lowerBound].start) <= longestStretch {
                last.range = last.range.lowerBound..<index + 1
                out[out.count - 1] = last
            } else {
                out.append(Stretch(range: index..<index + 1, language: heard[index]))
            }
        }
        return out
    }

    /// A stretch's lines, reaching halfway into the pause either side: a translated line's times can stop short of the speech.
    private static func span(
        of range: Range<Int>, in segments: [TranscriptionSegment], bounds: (before: Double?, after: Double?),
        sampleCount: Int, sampleRate: Int
    ) -> Range<Int>? {
        let reach = reach(of: range, in: segments, bounds: bounds)
        return samples(from: reach.start, to: reach.end, sampleCount: sampleCount, sampleRate: sampleRate)
    }

    /// A span's seconds, before they are cut to the samples at hand.
    static func reach(
        of range: Range<Int>, in segments: [TranscriptionSegment], bounds: (before: Double?, after: Double?)
    ) -> (start: Double, end: Double) {
        let start = Double(segments[range.lowerBound].start)
        let end = Double(segments[range.upperBound - 1].end)
        let before = range.lowerBound > 0 ? Double(segments[range.lowerBound - 1].end) : bounds.before ?? -Double.infinity
        let after = range.upperBound < segments.count ? Double(segments[range.upperBound].start) : bounds.after ?? Double.infinity
        return (
            before < start ? max(start - pauseReach, (before + start) / 2) : start,
            after > end ? min(end + pauseReach, (end + after) / 2) : end
        )
    }

    private static func samples(from start: Double, to end: Double, sampleCount: Int, sampleRate: Int) -> Range<Int>? {
        let lower = max(0, Int(start * Double(sampleRate)))
        let upper = min(sampleCount, Int(end * Double(sampleRate)))
        return upper > lower ? lower..<upper : nil
    }
}
