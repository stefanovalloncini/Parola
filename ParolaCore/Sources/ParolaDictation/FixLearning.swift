import Foundation
import ParolaCore

/// A word the user changed by hand right after dictating it: what the speech model wrote, and what the user wrote instead.
public struct LearnedPair: Sendable, Hashable {
    public let heard: String
    public let written: String
    /// The written form reads as a name or a term: capitalised mid-sentence, with inner capitals, or with digits.
    public let writtenLooksLikeName: Bool

    public init(heard: String, written: String, writtenLooksLikeName: Bool = false) {
        self.heard = heard
        self.written = written
        self.writtenLooksLikeName = writtenLooksLikeName
    }

    public static func == (lhs: LearnedPair, rhs: LearnedPair) -> Bool {
        lhs.heard == rhs.heard && lhs.written == rhs.written
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(heard)
        hasher.combine(written)
    }

    /// The same for any case, so a pair turned down once stays turned down.
    public var key: String { heard.lowercased() + " → " + written.lowercased() }
}

/// Where a dictation went in a field: the text it landed between, as the field read right after it went in.
public struct FixAnchor: Sendable, Equatable {
    public let before: String
    public let inserted: String
    public let after: String
    /// How many characters stood before the inserted text, so a repeated stretch of text is found at the right place.
    public let offset: Int

    static let contextLength = 40

    public init(before: String, inserted: String, after: String, offset: Int) {
        self.before = before
        self.inserted = inserted
        self.after = after
        self.offset = offset
    }

    /// Finds `inserted` in `value`: ending at the caret (UTF-16) when it does, else where it appears only once. Nil when it isn't there.
    public init?(value: String, caret: Int?, inserted: String) {
        guard !inserted.isEmpty else { return nil }
        let found = value.ranges(of: inserted)
        let atCaret = caret.flatMap { caret in found.first { value.utf16.distance(from: value.startIndex, to: $0.upperBound) == caret } }
        guard let range = atCaret ?? (found.count == 1 ? found[0] : nil) else { return nil }
        self.init(
            before: String(value[..<range.lowerBound].suffix(Self.contextLength)),
            inserted: inserted,
            after: String(value[range.upperBound...].prefix(Self.contextLength)),
            offset: value.distance(from: value.startIndex, to: range.lowerBound)
        )
    }

    /// What stands between the two stretches of text around the insertion now, or nil once either has changed or gone.
    public func region(in value: String) -> String? {
        let start: String.Index
        if before.isEmpty {
            start = value.startIndex
        } else {
            let wanted = offset
            let ends = value.ranges(of: before).map(\.upperBound)
            guard let nearest = ends.min(by: {
                abs(value.distance(from: value.startIndex, to: $0) - wanted) < abs(value.distance(from: value.startIndex, to: $1) - wanted)
            }) else { return nil }
            start = nearest
        }
        let rest = value[start...]
        guard !after.isEmpty else { return String(rest) }
        guard let end = rest.firstRange(of: after)?.lowerBound else { return nil }
        return String(rest[..<end])
    }
}

/// Decides whether a hand edit of a dictation teaches the word list something.
public enum FixLearning {
    /// One word, or a two-word name, replaced by one or two words of a similar shape, with the rest left as it was.
    /// A deletion, a change of case, a rewrite or several changes teach nothing. With nothing after the insertion, words typed on at its end are allowed.
    /// `textBefore` is what the field holds before the dictation, which tells whether the change starts a sentence.
    public static func learnedPair(inserted: String, edited: String, typingOnAllowed: Bool, textBefore: String = "") -> LearnedPair? {
        let old = words(inserted), new = words(edited)
        guard !old.isEmpty, old.count <= 400, new.count <= 400 else { return nil }
        var hunks = changes(from: old, to: new)
        let typedOn = typingOnAllowed && hunks.last.map { $0.old.upperBound == old.count && $0.new.upperBound == new.count } == true
        if typedOn, let last = hunks.last, last.old.isEmpty {
            hunks.removeLast()
        }
        guard hunks.count == 1, let hunk = hunks.first, (1...2).contains(hunk.old.count), !hunk.new.isEmpty else { return nil }
        let heard = trimmed(old[hunk.old].joined(separator: " "))
        let lengths = typedOn ? Array(1...min(2, hunk.new.count)) : (hunk.new.count <= 2 ? [hunk.new.count] : [])
        for length in lengths {
            let written = trimmed(new[hunk.new.lowerBound..<(hunk.new.lowerBound + length)].joined(separator: " "))
            if !heard.isEmpty, !written.isEmpty, heard.lowercased() != written.lowercased(), isSimilarShape(heard, written) {
                let previous = hunk.new.lowerBound > 0 ? new[hunk.new.lowerBound - 1] : textBefore
                return LearnedPair(heard: heard, written: written, writtenLooksLikeName: looksLikeName(written, startsSentence: startsSentence(after: previous)))
            }
        }
        return nil
    }

    /// An entry rewrites every later occurrence, so a swap between two real words ("their → there") must never become one.
    /// Worth learning when a heard word is misspelled in the dictation's language, or when the written form is a name or a term.
    public static func isWorthLearning(_ pair: LearnedPair, isKnownWord: (String) -> Bool) -> Bool {
        if pair.writtenLooksLikeName { return true }
        return words(pair.heard).map(trimmed).contains { !$0.isEmpty && !isKnownWord($0) }
    }

    static func looksLikeName(_ written: String, startsSentence: Bool) -> Bool {
        words(written).enumerated().contains { index, word in
            let letters = Array(word.drop { !$0.isLetter && !$0.isNumber })
            guard let first = letters.first else { return false }
            if letters.contains(where: \.isNumber) { return true }
            if letters.dropFirst().contains(where: \.isUppercase) { return true }
            return first.isUppercase && (index > 0 || !startsSentence)
        }
    }

    private static func startsSentence(after previous: String) -> Bool {
        let tail = previous.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = tail.last else { return true }
        return ".!?…:".contains(last) || previous.last?.isNewline == true
    }

    /// Close enough in spelling or in sound to be the same word misheard, not a different word.
    public static func isSimilarShape(_ heard: String, _ written: String) -> Bool {
        let a = letters(heard), b = letters(written)
        guard !a.isEmpty, !b.isEmpty, max(a.count, b.count) >= 3, min(a.count, b.count) >= 2 else { return false }
        let longest = max(a.count, b.count)
        if distance(a, b) <= max(1, longest * 2 / 5) { return true }
        let soundA = sound(of: a), soundB = sound(of: b)
        guard soundA.count >= 2, soundB.count >= 2 else { return false }
        return soundA == soundB || (min(soundA.count, soundB.count) >= 4 && distance(soundA, soundB) <= 1)
    }

    /// The entry to add for `pair`, or nil when the list already has an entry for what was heard or the user turned this pair down.
    public static func entry(for pair: LearnedPair, in rules: [FindReplaceRule], rejected: Set<String>, now: Date = Date()) -> FindReplaceRule? {
        guard !rejected.contains(pair.key) else { return nil }
        let heard = pair.heard.lowercased()
        guard !rules.contains(where: { $0.find.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == heard }) else { return nil }
        return FindReplaceRule(
            find: pair.heard, replace: pair.written, wholeWord: true, appliesTo: .dictation, source: .learned, created: now
        )
    }

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .punctuationCharacters.union(.symbols).union(.whitespaces))
    }

    private static func letters(_ text: String) -> [Character] {
        Array(text.lowercased().filter(\.isLetter))
    }

    private static let soundGroups: [Character: Character] = [
        "c": "k", "q": "k", "g": "k", "j": "k", "x": "k",
        "z": "s", "b": "p", "d": "t", "v": "f",
    ]

    /// A rough consonant skeleton: vowels and soft letters dropped, letters that sound alike grouped, doubles collapsed.
    private static func sound(of letters: [Character]) -> [Character] {
        let plain = String(letters).folding(options: .diacriticInsensitive, locale: nil).replacingOccurrences(of: "ph", with: "f")
        var skeleton: [Character] = []
        for letter in plain where !"aeiouyhw".contains(letter) {
            let grouped = soundGroups[letter] ?? letter
            if skeleton.last != grouped { skeleton.append(grouped) }
        }
        return skeleton
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var previous = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var current = [i + 1]
            for (j, y) in b.enumerated() {
                current.append(min(previous[j + 1] + 1, current[j] + 1, previous[j] + (x == y ? 0 : 1)))
            }
            previous = current
        }
        return previous[b.count]
    }

    /// The stretches that differ between the two word lists, along their longest common run.
    private static func changes(from old: [String], to new: [String]) -> [(old: Range<Int>, new: Range<Int>)] {
        var common = Array(repeating: Array(repeating: 0, count: new.count + 1), count: old.count + 1)
        for i in stride(from: old.count - 1, through: 0, by: -1) {
            for j in stride(from: new.count - 1, through: 0, by: -1) {
                common[i][j] = old[i] == new[j] ? common[i + 1][j + 1] + 1 : max(common[i + 1][j], common[i][j + 1])
            }
        }
        var hunks: [(old: Range<Int>, new: Range<Int>)] = []
        var i = 0, j = 0, oldStart = 0, newStart = 0
        func close() {
            if oldStart < i || newStart < j { hunks.append((oldStart..<i, newStart..<j)) }
        }
        while i < old.count, j < new.count {
            if old[i] == new[j] {
                close()
                i += 1
                j += 1
                oldStart = i
                newStart = j
            } else if common[i + 1][j] >= common[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        i = old.count
        j = new.count
        close()
        return hunks
    }
}

/// What a watched field shows on one read.
public enum FixFieldReading: Sendable, Equatable {
    /// The field's text, and where its caret ends in UTF-16 units when the field says.
    case text(String, caret: Int?)
    case secure
    /// Focus moved to another element, or the field can no longer be read.
    case left
}

/// The focused field a dictation went into. Each read blocks on Accessibility, so implementations read off the main actor.
public protocol FixWatchField: Sendable {
    func read() async -> FixFieldReading
}

/// Watches the field a dictation went into for a short while, and reports the word the user fixed there, if any.
public struct FixWatch<C: Clock>: Sendable where C.Duration == Duration {
    public var interval: Duration = .milliseconds(500)
    public var limit: Duration = .seconds(60)
    /// How long a change has to stay as it is before it counts, so a word still being typed isn't learned half way.
    public var settle: Duration = .seconds(2)
    public var anchorAttempts = 4
    let clock: C

    public init(clock: C) {
        self.clock = clock
    }

    /// Ends when focus leaves the field, at the time limit, on a secure field, or once the text around the dictation is gone, as when a message is sent.
    @concurrent
    public func run(inserted: String, field: some FixWatchField) async -> LearnedPair? {
        guard let (anchor, first) = await anchored(inserted: inserted, field: field) else { return nil }
        let start = clock.now
        var last = first
        var changedAt = start
        var candidate: LearnedPair?
        while start.duration(to: clock.now) < limit {
            do { try await clock.sleep(for: interval) } catch { return nil }
            guard !Task.isCancelled else { return nil }
            switch await field.read() {
            case .secure: return nil
            case .left: return candidate
            case .text(let value, _):
                if value != last {
                    guard let region = anchor.region(in: value) else { return candidate }
                    last = value
                    changedAt = clock.now
                    candidate = FixLearning.learnedPair(
                        inserted: inserted, edited: region, typingOnAllowed: anchor.after.isEmpty, textBefore: anchor.before
                    )
                } else if candidate != nil, changedAt.duration(to: clock.now) >= settle {
                    return candidate
                }
            }
        }
        return candidate
    }

    /// A paste can land a moment after the take reports it, so the first reads wait for the text to show up.
    private func anchored(inserted: String, field: some FixWatchField) async -> (FixAnchor, String)? {
        for _ in 0..<anchorAttempts {
            do { try await clock.sleep(for: interval) } catch { return nil }
            guard !Task.isCancelled, case .text(let value, let caret) = await field.read() else { return nil }
            if let anchor = FixAnchor(value: value, caret: caret, inserted: inserted) { return (anchor, value) }
        }
        return nil
    }
}
