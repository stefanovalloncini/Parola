import Foundation
import ParolaCore

struct TranscriptEditorBurst: Equatable {
    enum End: Equatable {
        case idle, caretJump, cut, crossedBoundary, resignedKey, leftEditing, undo, split, join, paste
    }

    struct Taken: Equatable {
        let ids: Set<TranscriptSegment.ID>
        let range: NSRange
        let typed: Bool
    }

    static let quiet: TimeInterval = 1
    /// Somebody who never pauses still has their words kept this often.
    static let longest: TimeInterval = 10

    private(set) var ids: Set<TranscriptSegment.ID> = []
    private(set) var range: NSRange?
    private(set) var lastEdit: TimeInterval?
    private(set) var caret: Int?
    private(set) var typed = false

    var isOpen: Bool { lastEdit != nil }

    mutating func touched(_ more: Set<TranscriptSegment.ID>, inserting: Bool = false) {
        ids.formUnion(more)
        if inserting { typed = true }
    }

    mutating func edited(_ edited: NSRange, delta: Int, ids more: Set<TranscriptSegment.ID>, at now: TimeInterval) {
        ids.formUnion(more)
        range = range.map { Self.moved($0, by: edited, delta: delta) } ?? edited
        if delta > 0 { typed = true }
        caret = NSMaxRange(edited)
        lastEdit = now
    }

    func isDue(at now: TimeInterval) -> Bool {
        guard let lastEdit else { return false }
        return now - lastEdit >= Self.quiet
    }

    func endsOnSelection(_ selection: NSRange) -> Bool {
        guard isOpen, let caret else { return false }
        return selection.length > 0 || selection.location != caret
    }

    mutating func take() -> Taken? {
        defer { self = TranscriptEditorBurst() }
        guard isOpen, let range else { return nil }
        return Taken(ids: ids, range: range, typed: typed)
    }

    static func moved(_ old: NSRange, by edited: NSRange, delta: Int) -> NSRange {
        let preEnd = edited.location + edited.length - delta
        let low = old.location <= edited.location ? old.location : (old.location >= preEnd ? old.location + delta : edited.location)
        let high = NSMaxRange(old) <= edited.location ? NSMaxRange(old) : (NSMaxRange(old) >= preEnd ? NSMaxRange(old) + delta : NSMaxRange(edited))
        let lower = min(low, edited.location)
        return NSRange(location: lower, length: max(max(high, NSMaxRange(edited)) - lower, 0))
    }

    static func typingIndex(selection: NSRange, in string: NSString) -> Int? {
        guard string.length > 0 else { return nil }
        let caret = min(max(selection.location, 0), string.length - 1)
        guard selection.length == 0, caret > 0 else { return caret }
        return string.character(at: caret - 1) == 0x0A ? caret : caret - 1
    }

    static func ids(in text: NSAttributedString, range: NSRange) -> Set<TranscriptSegment.ID> {
        var ids = Set<TranscriptSegment.ID>()
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: text.length))
        guard clamped.length > 0 else { return ids }
        text.enumerateAttribute(.parolaSegment, in: clamped) { value, _, _ in
            if let id = value as? TranscriptSegment.ID { ids.insert(id) }
        }
        return ids
    }

    static func deletionCrossesBoundary(_ range: NSRange, in text: NSAttributedString) -> Bool {
        guard range.length > 0 else { return false }
        var ids = ids(in: text, range: range)
        let string = text.string as NSString
        if range.location > 0, range.location <= string.length, string.character(at: range.location - 1) != 0x0A,
           let before = text.attribute(.parolaSegment, at: range.location - 1, effectiveRange: nil) as? TranscriptSegment.ID {
            ids.insert(before)
        }
        return ids.count > 1
    }

    static func wordStart(_ caret: Int, in string: NSString) -> Int {
        guard caret > 0, caret < string.length, !isSpace(string.character(at: caret)) else { return caret }
        var location = caret
        while location > 0, !isSpace(string.character(at: location - 1)) { location -= 1 }
        return location
    }

    /// The caret stands behind a space with no word after it yet: the space a commit would tidy away.
    static func awaitsWord(selection: NSRange, in string: NSString) -> Bool {
        guard selection.length == 0, selection.location > 0, selection.location < string.length else { return false }
        return string.character(at: selection.location - 1) == 0x20 && isSpace(string.character(at: selection.location))
    }

    static func pasted(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
            .replacingOccurrences(of: "\t", with: " ")
    }

    static func joinRange(caret: Int, forward: Bool, in string: NSString) -> NSRange? {
        let newline = forward ? caret : caret - 1
        guard newline >= 0, newline < string.length - 1, string.character(at: newline) == 0x0A else { return nil }
        return NSRange(location: newline, length: 1)
    }

    static func filler(deleting range: NSRange, in string: NSString) -> String {
        guard range.length > 0, range.location > 0, NSMaxRange(range) < string.length,
              string.rangeOfCharacter(from: .newlines, options: [], range: range).location != NSNotFound,
              !isSpace(string.character(at: range.location - 1)), !isSpace(string.character(at: NSMaxRange(range))),
              isSpace(string.character(at: range.location)) || isSpace(string.character(at: NSMaxRange(range) - 1))
        else { return "" }
        return " "
    }

    static func isSpace(_ unit: unichar) -> Bool {
        guard let scalar = UnicodeScalar(unit) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
}
