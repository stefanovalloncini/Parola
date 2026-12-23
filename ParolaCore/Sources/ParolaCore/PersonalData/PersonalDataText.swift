import Foundation

/// Text read by UTF-16 offsets, as the patterns count them.
struct PersonalDataText: Sendable {
    let string: String
    let length: Int

    init(_ string: String) {
        self.string = string
        length = string.utf16.count
    }

    func substring(_ range: Range<Int>) -> String {
        (string as NSString).substring(with: NSRange(location: range.lowerBound, length: range.count))
    }

    /// Up to `count` units before `offset`, or fewer at the start.
    func before(_ offset: Int, _ count: Int) -> String { substring(max(0, offset - count)..<offset) }

    func after(_ offset: Int, _ count: Int) -> String { substring(offset..<min(length, offset + count)) }
}

/// A stretch of text to hide.
struct PersonalDataMatch: Sendable, Equatable {
    var range: Range<Int>
    var kind: PersonalDataKind
    /// What makes two stretches one finding: the digits of a number, the letters of an address, the person.
    var key: String
    /// The rest of the number before it, on the other side of what someone said meanwhile.
    var continues = false

    var id: String { "\(kind.rawValue):\(key)" }

    /// Overlapping stretches become one that covers them all, as the kind that says the most.
    static func merged(_ matches: [PersonalDataMatch]) -> [PersonalDataMatch] {
        var out: [PersonalDataMatch] = []
        for match in matches.sorted(by: { ($0.range.lowerBound, $0.kind.rank) < ($1.range.lowerBound, $1.kind.rank) }) {
            guard let last = out.last, match.range.lowerBound < last.range.upperBound else {
                out.append(match)
                continue
            }
            let range = last.range.lowerBound..<max(last.range.upperBound, match.range.upperBound)
            let kept = match.kind.rank < last.kind.rank ? match : last
            out[out.count - 1] = PersonalDataMatch(range: range, kind: kept.kind, key: kept.key, continues: last.id == match.id ? last.continues || match.continues : last.continues && match.continues)
        }
        return out
    }
}

/// A pattern matched against ``PersonalDataText``.
struct PersonalDataPattern: @unchecked Sendable { // NSRegularExpression is immutable and safe to share.
    private let regex: NSRegularExpression

    /// `pattern` is a constant of the finder, or built from escaped text.
    init(_ pattern: String, caseSensitive: Bool = false) {
        do {
            regex = try NSRegularExpression(pattern: pattern, options: caseSensitive ? [] : [.caseInsensitive])
        } catch {
            preconditionFailure("personal data pattern: \(pattern)")
        }
    }

    func matches(in text: PersonalDataText) -> [NSTextCheckingResult] {
        regex.matches(in: text.string, range: NSRange(location: 0, length: text.length))
    }

    func ranges(in text: PersonalDataText, group: Int = 0) -> [Range<Int>] {
        matches(in: text).compactMap { Range($0.range(at: group)) }
    }

    func isFound(in string: String) -> Bool { lastStart(in: string) != nil }

    /// Where the last match starts, for asking which of two words is nearer.
    func lastStart(in string: String) -> Int? {
        regex.matches(in: string, range: NSRange(location: 0, length: string.utf16.count)).last?.range.location
    }

    /// The text of a group of the first match; nil when there is no match.
    func firstGroup(_ group: Int, in string: String) -> String? {
        guard let match = regex.firstMatch(in: string, range: NSRange(location: 0, length: string.utf16.count)),
              match.range(at: group).location != NSNotFound else { return nil }
        return (string as NSString).substring(with: match.range(at: group))
    }
}
