import Foundation

/// The segments picked in the list for one action: ⌘-click adds or drops one, ⇧-click takes the run between the last pick and this row.
struct SegmentSelection: Equatable {
    private(set) var ids: Set<Int> = []
    private(set) var anchor: Int?

    var isEmpty: Bool { ids.isEmpty }
    var count: Int { ids.count }

    mutating func toggle(_ id: Int) {
        if ids.remove(id) == nil { ids.insert(id) }
        anchor = id
    }

    /// `order` is the rows as the list shows them, so the run follows what the reader sees.
    mutating func extend(to id: Int, in order: [Int]) {
        guard let anchor, let from = order.firstIndex(of: anchor), let to = order.firstIndex(of: id) else {
            toggle(id)
            return
        }
        ids.formUnion(order[min(from, to)...max(from, to)])
    }

    /// Drops picks whose segment an edit has since removed.
    mutating func retain(_ valid: Set<Int>) {
        ids.formIntersection(valid)
        if let anchor, !valid.contains(anchor) { self.anchor = nil }
    }

    /// Picks exactly `ids`, the first as the row a ⇧-click extends from.
    mutating func select(_ ids: [Int]) {
        self.ids = Set(ids)
        anchor = ids.first
    }

    mutating func clear() {
        ids = []
        anchor = nil
    }

    /// What an action started on `row` covers: the whole selection when the row is in it, the row alone otherwise.
    func targets(forRow row: Int) -> Set<Int> {
        ids.contains(row) ? ids : [row]
    }

    /// The speaker a number key names: 1 to 9 are the transcript's speakers in the order they first talk, 0 clears the speaker.
    static func speaker(forDigit digit: Int, in speakers: [String]) -> String?? {
        if digit == 0 { return .some(nil) }
        guard speakers.indices.contains(digit - 1) else { return nil }
        return .some(speakers[digit - 1])
    }
}
