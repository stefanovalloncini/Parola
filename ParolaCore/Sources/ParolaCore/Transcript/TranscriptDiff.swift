import Foundation

/// Two transcripts of one recording compared word by word: which words stayed, which went and which came in, grouped into
/// changes that know when they were spoken. Words pair by text, ignoring case and punctuation when `Options` says so, and
/// where both carry measured times only within `Options.timeTolerance` of each other. Words found once on each side anchor
/// the alignment and the gaps between anchors are aligned exactly while small, so a long transcript costs about
/// O(n log n) and never more than `(n + m) × (anchorWorkPerWord + √gapCells)` steps.
public struct TranscriptDiff: Sendable, Equatable {
    public struct Options: Sendable, Equatable {
        public var ignoresCase: Bool
        public var ignoresPunctuation: Bool
        /// How far apart, in seconds, two words with measured times may be spoken and still be the same word.
        public var timeTolerance: Double

        public init(ignoresCase: Bool = true, ignoresPunctuation: Bool = true, timeTolerance: Double = 5) {
            self.ignoresCase = ignoresCase
            self.ignoresPunctuation = ignoresPunctuation
            self.timeTolerance = timeTolerance
        }

        public static let tolerant = Options()
        public static let exact = Options(ignoresCase: false, ignoresPunctuation: false)
    }

    public struct Word: Sendable, Equatable {
        /// As the transcript spells it, with the punctuation around it.
        public let text: String
        public let start: Double
        public let end: Double
        /// Measured from the audio, rather than shared out over its line.
        public let isTimed: Bool
        public let segmentID: Int

        public init(text: String, start: Double, end: Double, isTimed: Bool, segmentID: Int) {
            self.text = text
            self.start = start
            self.end = end
            self.isTimed = isTimed
            self.segmentID = segmentID
        }
    }

    public struct Change: Sendable, Equatable, Identifiable {
        public enum Kind: Sendable, Equatable {
            case added, removed, replaced
        }

        public let id: Int
        /// The words it takes out, by index into `TranscriptDiff.previous`.
        public let previous: Range<Int>
        /// The words it puts in, by index into `TranscriptDiff.current`.
        public let current: Range<Int>
        public let start: Double
        public let end: Double

        public var kind: Kind {
            previous.isEmpty ? .added : current.isEmpty ? .removed : .replaced
        }
    }

    /// A stretch of the two transcripts, in order: words both have, the same number on each side, or one change.
    public enum Run: Sendable, Equatable {
        case same(previous: Range<Int>, current: Range<Int>)
        case change(Int)
    }

    /// One block of the comparison: changes with words around them, or a stretch of the whole.
    public struct Excerpt: Sendable, Equatable, Identifiable {
        public let id: Int
        public let runs: [Run]
        /// The ids of the changes it holds.
        public let changes: Range<Int>
        /// When its first word is spoken, on either side.
        public let start: Double
        /// Words before it are left out.
        public let leadsIn: Bool
        /// Words after it are left out.
        public let trailsOff: Bool
    }

    public let previous: [Word]
    public let current: [Word]
    public let changes: [Change]
    public let runs: [Run]
    /// Steps the alignment took: words scanned for anchors, then cells of the exact gap alignments.
    let work: Int

    public init(previous: Transcript, current: Transcript, options: Options = .tolerant) {
        self.init(
            previous: Self.words(of: previous, options: options),
            current: Self.words(of: current, options: options),
            options: options
        )
    }

    public init(previous: [Word], current: [Word], options: Options = .tolerant) {
        var interned: [String: Int] = [:]
        func keyID(_ word: Word) -> Int {
            let key = Self.key(word.text, options: options)
            if let known = interned[key] { return known }
            interned[key] = interned.count
            return interned.count - 1
        }
        let a = previous.map(keyID)
        let b = current.map(keyID)
        let tolerance = options.timeTolerance
        var aligner = WordAligner(a: a, b: b) { i, j in
            let p = previous[i]
            let c = current[j]
            guard p.isTimed, c.isTimed else { return true }
            return abs((p.start + p.end) / 2 - (c.start + c.end) / 2) <= tolerance
        }
        let pairs = aligner.align()
        self.previous = previous
        self.current = current
        work = aligner.work
        (changes, runs) = Self.grouped(pairs, previous: previous, current: current)
    }

    /// The most steps two word lists of these lengths can cost.
    static func workLimit(previous: Int, current: Int) -> Int {
        (previous + current) * (WordAligner.anchorWorkPerWord + Int(Double(WordAligner.gapCells).squareRoot()))
    }

    // MARK: - Words

    /// The transcript's words in order. A line's word times are used when its words spell its text; otherwise its span is
    /// shared out by length. Ignoring punctuation, a token that is only punctuation rides on the word before it.
    public static func words(of transcript: Transcript, options: Options = .tolerant) -> [Word] {
        var words: [Word] = []
        var waiting: [String] = []
        for segment in transcript.segments {
            let tokens = segment.text.split(whereSeparator: \.isWhitespace).map(String.init)
            guard !tokens.isEmpty else { continue }
            let spans = measuredSpans(of: segment, tokens: tokens) ?? sharedOut(tokens, from: segment.start, to: segment.end)
            for (token, span) in zip(tokens, spans) {
                if options.ignoresPunctuation, key(token, options: options).isEmpty {
                    if let last = words.last, last.segmentID == segment.id {
                        words[words.count - 1] = last.appending(token, until: span.end)
                    } else {
                        waiting.append(token)
                    }
                    continue
                }
                let text = (waiting + [token]).joined(separator: " ")
                waiting = []
                words.append(Word(text: text, start: span.start, end: span.end, isTimed: span.timed, segmentID: segment.id))
            }
        }
        if !waiting.isEmpty, let last = words.last {
            words[words.count - 1] = last.appending(waiting.joined(separator: " "), until: last.end)
        }
        return words
    }

    private typealias Span = (start: Double, end: Double, timed: Bool)

    private static func measuredSpans(of segment: TranscriptSegment, tokens: [String]) -> [Span]? {
        guard let words = segment.words, words.count == tokens.count,
              zip(words, tokens).allSatisfy({ $0.word.trimmingCharacters(in: .whitespacesAndNewlines) == $1 }) else { return nil }
        return words.map { ($0.start, max($0.end, $0.start), $0.estimated != true) }
    }

    private static func sharedOut(_ tokens: [String], from start: Double, to end: Double) -> [Span] {
        let total = Double(tokens.reduce(0) { $0 + $1.count })
        let length = max(end - start, 0)
        var cursor = start
        return tokens.enumerated().map { index, token -> Span in
            let wordEnd = index == tokens.count - 1 ? start + length : cursor + length * Double(token.count) / max(total, 1)
            defer { cursor = wordEnd }
            return (cursor, wordEnd, false)
        }
    }

    static func key(_ text: String, options: Options) -> String {
        var key = text
        if options.ignoresPunctuation {
            key = String(String.UnicodeScalarView(key.unicodeScalars.filter {
                !CharacterSet.punctuationCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)
            }))
        }
        return options.ignoresCase ? key.lowercased() : key
    }

    // MARK: - Changes

    /// Line breaks that fall within this many seconds of each other on both sides cut a long change in two.
    static let lineBreakTolerance = 1.0

    private static func grouped(_ pairs: [(Int, Int)], previous: [Word], current: [Word]) -> ([Change], [Run]) {
        var changes: [Change] = []
        var runs: [Run] = []
        func addGap(_ removed: Range<Int>, _ added: Range<Int>) {
            for (out, inserted) in splitAtLineBreaks(removed, added, previous: previous, current: current) {
                let spoken = out.map { previous[$0] } + inserted.map { current[$0] }
                let change = Change(
                    id: changes.count, previous: out, current: inserted,
                    start: spoken.map(\.start).min() ?? 0, end: spoken.map(\.end).max() ?? 0
                )
                changes.append(change)
                runs.append(.change(change.id))
            }
        }
        var i = 0
        var j = 0
        for (pi, pj) in pairs {
            if pi > i || pj > j { addGap(i..<pi, j..<pj) }
            if case .same(let p, let c)? = runs.last, p.upperBound == pi, c.upperBound == pj {
                runs[runs.count - 1] = .same(previous: p.lowerBound..<pi + 1, current: c.lowerBound..<pj + 1)
            } else {
                runs.append(.same(previous: pi..<pi + 1, current: pj..<pj + 1))
            }
            i = pi + 1
            j = pj + 1
        }
        if i < previous.count || j < current.count { addGap(i..<previous.count, j..<current.count) }
        return (changes, runs)
    }

    /// A change with words on both sides is cut wherever both transcripts start a new line at about the same time, so two
    /// texts that share no words still pair up line by line.
    private static func splitAtLineBreaks(
        _ removed: Range<Int>, _ added: Range<Int>, previous: [Word], current: [Word]
    ) -> [(Range<Int>, Range<Int>)] {
        guard !removed.isEmpty, !added.isEmpty else { return [(removed, added)] }
        let breaksA = lineBreaks(in: removed, of: previous)
        let breaksB = lineBreaks(in: added, of: current)
        var pieces: [(Range<Int>, Range<Int>)] = []
        var fromA = removed.lowerBound
        var fromB = added.lowerBound
        var k = 0
        for cut in breaksA {
            while k < breaksB.count, breaksB[k].time < cut.time - lineBreakTolerance { k += 1 }
            guard k < breaksB.count, abs(breaksB[k].time - cut.time) <= lineBreakTolerance else { continue }
            pieces.append((fromA..<cut.index, fromB..<breaksB[k].index))
            fromA = cut.index
            fromB = breaksB[k].index
            k += 1
        }
        pieces.append((fromA..<removed.upperBound, fromB..<added.upperBound))
        return pieces
    }

    private static func lineBreaks(in range: Range<Int>, of words: [Word]) -> [(index: Int, time: Double)] {
        guard range.count > 1 else { return [] }
        return (range.lowerBound + 1..<range.upperBound).compactMap { k in
            words[k - 1].segmentID == words[k].segmentID ? nil : (k, (words[k - 1].end + words[k].start) / 2)
        }
    }

    // MARK: - Excerpts

    /// The changes with up to `context` words either side; two changes closer than twice that share one excerpt.
    public func excerpts(context: Int) -> [Excerpt] {
        let context = max(context, 0)
        var groups: [ClosedRange<Int>] = []
        for index in runs.indices {
            guard case .change = runs[index] else { continue }
            if let last = groups.last, sameWords(between: last.upperBound, and: index) <= 2 * context {
                groups[groups.count - 1] = last.lowerBound...index
            } else {
                groups.append(index...index)
            }
        }
        return groups.enumerated().map { number, group in
            var shown: [Run] = []
            var leadsIn = false
            var trailsOff = false
            if group.lowerBound > 0, case .same(let p, let c) = runs[group.lowerBound - 1] {
                let keep = min(context, p.count)
                if keep > 0 { shown.append(.same(previous: p.upperBound - keep..<p.upperBound, current: c.upperBound - keep..<c.upperBound)) }
                leadsIn = keep < p.count || group.lowerBound > 1
            }
            shown += runs[group]
            if group.upperBound + 1 < runs.count, case .same(let p, let c) = runs[group.upperBound + 1] {
                let keep = min(context, p.count)
                if keep > 0 { shown.append(.same(previous: p.lowerBound..<p.lowerBound + keep, current: c.lowerBound..<c.lowerBound + keep)) }
                trailsOff = keep < p.count || group.upperBound + 2 < runs.count
            }
            return excerpt(number, shown, firstChange: 0, leadsIn: leadsIn, trailsOff: trailsOff)
        }
    }

    /// Everything, in excerpts of about `wordsPerExcerpt` words that end where the current transcript starts a new line.
    public func excerptsShowingAll(wordsPerExcerpt limit: Int = 80) -> [Excerpt] {
        let limit = max(limit, 1)
        var excerpts: [Excerpt] = []
        var shown: [Run] = []
        var count = 0
        var changesSeen = 0
        func close() {
            guard !shown.isEmpty else { return }
            excerpts.append(excerpt(excerpts.count, shown, firstChange: changesSeen, leadsIn: false, trailsOff: false))
            shown = []
            count = 0
        }
        for run in runs {
            switch run {
            case .change(let id):
                shown.append(run)
                count += max(changes[id].previous.count, changes[id].current.count)
                changesSeen = id + 1
            case .same(let p, let c):
                var from = 0
                for offset in 0..<p.count {
                    let j = c.lowerBound + offset
                    let atLineBreak = j > 0 && current[j - 1].segmentID != current[j].segmentID
                    if count >= 3 * limit || (count >= limit && atLineBreak) {
                        if offset > from {
                            shown.append(.same(previous: p.lowerBound + from..<p.lowerBound + offset, current: c.lowerBound + from..<c.lowerBound + offset))
                        }
                        close()
                        from = offset
                    }
                    count += 1
                }
                if p.count > from {
                    shown.append(.same(previous: p.lowerBound + from..<p.upperBound, current: c.lowerBound + from..<c.upperBound))
                }
            }
        }
        close()
        return excerpts
    }

    private func sameWords(between earlier: Int, and later: Int) -> Int {
        guard later > earlier + 1 else { return 0 }
        return runs[earlier + 1..<later].reduce(0) { total, run in
            if case .same(let p, _) = run { return total + p.count }
            return total
        }
    }

    private func excerpt(_ id: Int, _ shown: [Run], firstChange: Int, leadsIn: Bool, trailsOff: Bool) -> Excerpt {
        let ids = shown.compactMap { run -> Int? in
            if case .change(let id) = run { return id }
            return nil
        }
        let held = ids.first.map { $0..<(ids[ids.count - 1] + 1) } ?? firstChange..<firstChange
        return Excerpt(id: id, runs: shown, changes: held, start: shown.first.map(start(of:)) ?? 0, leadsIn: leadsIn, trailsOff: trailsOff)
    }

    private func start(of run: Run) -> Double {
        switch run {
        case .change(let id): changes[id].start
        case .same(let p, let c): min(previous[p.lowerBound].start, current[c.lowerBound].start)
        }
    }

    public static func == (lhs: TranscriptDiff, rhs: TranscriptDiff) -> Bool {
        lhs.previous == rhs.previous && lhs.current == rhs.current && lhs.changes == rhs.changes && lhs.runs == rhs.runs
    }
}

private extension TranscriptDiff.Word {
    func appending(_ token: String, until spokenEnd: Double) -> TranscriptDiff.Word {
        TranscriptDiff.Word(text: text + " " + token, start: start, end: max(end, spokenEnd), isTimed: isTimed, segmentID: segmentID)
    }
}

/// Pairs equal words of two key lists in order. Words found once on each side anchor the pairing, their longest run in
/// order kept; the boxes between anchors are worked the same way, and a box with no anchor is aligned exactly while it
/// is at most `gapCells` cells, else left as one change. Anchor passes stop after `anchorWorkPerWord` visits per word.
struct WordAligner {
    static let anchorWorkPerWord = 32
    static let gapCells = 160_000

    private struct Box {
        var aLo: Int
        var aHi: Int
        var bLo: Int
        var bHi: Int
    }

    let a: [Int]
    let b: [Int]
    let near: (Int, Int) -> Bool
    private(set) var work = 0

    init(a: [Int], b: [Int], near: @escaping (Int, Int) -> Bool) {
        self.a = a
        self.b = b
        self.near = near
    }

    mutating func align() -> [(Int, Int)] {
        var pairs: [(Int, Int)] = []
        var anchorWork = 0
        let anchorBudget = (a.count + b.count) * Self.anchorWorkPerWord
        var boxes = [Box(aLo: 0, aHi: a.count, bLo: 0, bHi: b.count)]
        while var box = boxes.popLast() {
            while box.aLo < box.aHi, box.bLo < box.bHi, same(box.aLo, box.bLo) {
                pairs.append((box.aLo, box.bLo))
                box.aLo += 1
                box.bLo += 1
            }
            while box.aLo < box.aHi, box.bLo < box.bHi, same(box.aHi - 1, box.bHi - 1) {
                box.aHi -= 1
                box.bHi -= 1
                pairs.append((box.aHi, box.bHi))
            }
            guard box.aLo < box.aHi, box.bLo < box.bHi else { continue }
            let size = (box.aHi - box.aLo) + (box.bHi - box.bLo)
            if anchorWork + size <= anchorBudget {
                anchorWork += size
                work += size
                let anchors = uniqueAnchors(in: box)
                if !anchors.isEmpty {
                    var aFrom = box.aLo
                    var bFrom = box.bLo
                    for (i, j) in anchors {
                        pairs.append((i, j))
                        boxes.append(Box(aLo: aFrom, aHi: i, bLo: bFrom, bHi: j))
                        aFrom = i + 1
                        bFrom = j + 1
                    }
                    boxes.append(Box(aLo: aFrom, aHi: box.aHi, bLo: bFrom, bHi: box.bHi))
                    continue
                }
            }
            pairs += exactPairs(in: box)
        }
        pairs.sort { $0.0 < $1.0 }
        return pairs
    }

    private func same(_ i: Int, _ j: Int) -> Bool {
        a[i] == b[j] && near(i, j)
    }

    private func uniqueAnchors(in box: Box) -> [(Int, Int)] {
        var onceInA: [Int: Int] = [:]
        for i in box.aLo..<box.aHi { onceInA[a[i]] = onceInA[a[i]] == nil ? i : -1 }
        var onceInB: [Int: Int] = [:]
        for j in box.bLo..<box.bHi { onceInB[b[j]] = onceInB[b[j]] == nil ? j : -1 }
        var candidates: [(Int, Int)] = []
        for i in box.aLo..<box.aHi {
            guard onceInA[a[i]] == i, let j = onceInB[a[i]], j >= 0, near(i, j) else { continue }
            candidates.append((i, j))
        }
        return longestInOrder(candidates)
    }

    /// The longest subsequence of `pairs`, already in order of their first index, whose second index rises too.
    private func longestInOrder(_ pairs: [(Int, Int)]) -> [(Int, Int)] {
        guard !pairs.isEmpty else { return [] }
        var tails: [Int] = []
        var before = [Int](repeating: -1, count: pairs.count)
        for (k, pair) in pairs.enumerated() {
            var lo = 0
            var hi = tails.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if pairs[tails[mid]].1 < pair.1 { lo = mid + 1 } else { hi = mid }
            }
            if lo > 0 { before[k] = tails[lo - 1] }
            if lo == tails.count { tails.append(k) } else { tails[lo] = k }
        }
        var chain: [(Int, Int)] = []
        var k = tails[tails.count - 1]
        while k >= 0 {
            chain.append(pairs[k])
            k = before[k]
        }
        return chain.reversed()
    }

    /// The longest common subsequence of the box, filled from its end so it can be read from its start.
    private mutating func exactPairs(in box: Box) -> [(Int, Int)] {
        let n = box.aHi - box.aLo
        let m = box.bHi - box.bLo
        guard n * m <= Self.gapCells else { return [] }
        work += n * m
        let width = m + 1
        var length = [UInt16](repeating: 0, count: (n + 1) * width)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                length[i * width + j] = same(box.aLo + i, box.bLo + j)
                    ? length[(i + 1) * width + j + 1] + 1
                    : max(length[(i + 1) * width + j], length[i * width + j + 1])
            }
        }
        var pairs: [(Int, Int)] = []
        var i = 0
        var j = 0
        while i < n, j < m {
            if same(box.aLo + i, box.bLo + j), length[i * width + j] == length[(i + 1) * width + j + 1] + 1 {
                pairs.append((box.aLo + i, box.bLo + j))
                i += 1
                j += 1
            } else if length[(i + 1) * width + j] >= length[i * width + j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return pairs
    }
}
