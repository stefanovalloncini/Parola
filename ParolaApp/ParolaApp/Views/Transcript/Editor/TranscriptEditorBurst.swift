import Foundation
import ParolaCore

struct TranscriptEditorBurst: Equatable {
    enum End: Equatable {
        case idle, caretJump, cut, crossedBoundary, resignedKey, leftEditing, undo
    }

    struct Taken: Equatable {
        let ids: Set<TranscriptSegment.ID>
        let range: NSRange
        let typed: Bool
    }

    static let quiet: TimeInterval = 1

    private(set) var ids: Set<TranscriptSegment.ID> = []
    private(set) var range: NSRange?
    private(set) var lastEdit: TimeInterval?
    private(set) var caret: Int?
    private(set) var typed = false

    var isOpen: Bool { lastEdit != nil }

    mutating func touched(_ more: Set<TranscriptSegment.ID>) {
        ids.formUnion(more)
    }

    mutating func edited(_ edited: NSRange, delta: Int, ids more: Set<TranscriptSegment.ID>, at now: TimeInterval) {
        ids.formUnion(more)
        range = range.map { Self.moved($0, by: edited, delta: delta) } ?? edited
        if delta > 0 || edited.length > 0 { typed = true }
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
}
