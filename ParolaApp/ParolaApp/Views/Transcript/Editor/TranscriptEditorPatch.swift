import Foundation

enum TranscriptEditorPatch {
    struct Hunk: Equatable, Sendable {
        let old: Range<Int>
        let new: Range<Int>
    }

    struct Replacement: Equatable, Sendable {
        let range: NSRange
        let paragraphs: Range<Int>
    }

    nonisolated static func hunks<Paragraph: Hashable>(from old: [Paragraph], to new: [Paragraph]) -> [Hunk] {
        let difference = new.difference(from: old)
        guard !difference.isEmpty else { return [] }
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var hunks: [Hunk] = []
        var i = 0
        var j = 0
        while i < old.count || j < new.count {
            if i < old.count, j < new.count, !removed.contains(i), !inserted.contains(j) {
                i += 1
                j += 1
                continue
            }
            let oldStart = i
            let newStart = j
            while (i < old.count && removed.contains(i)) || (j < new.count && inserted.contains(j)) {
                while i < old.count, removed.contains(i) { i += 1 }
                while j < new.count, inserted.contains(j) { j += 1 }
            }
            hunks.append(Hunk(old: oldStart..<i, new: newStart..<j))
        }
        return hunks
    }

    nonisolated static func replacements(_ hunks: [Hunk], oldStarts: [Int]) -> [Replacement] {
        hunks.map { hunk in
            let location = oldStarts[hunk.old.lowerBound]
            return Replacement(
                range: NSRange(location: location, length: oldStarts[hunk.old.upperBound] - location),
                paragraphs: hunk.new
            )
        }
    }

    nonisolated static func mapped(_ location: Int, through hunks: [Hunk], oldStarts: [Int], newStarts: [Int]) -> Int {
        var shift = 0
        for hunk in hunks {
            let oldLow = oldStarts[hunk.old.lowerBound]
            let oldHigh = oldStarts[hunk.old.upperBound]
            if location < oldLow || (location == oldLow && !hunk.old.isEmpty) { break }
            if location < oldHigh { return newStarts[hunk.new.lowerBound] }
            shift = newStarts[hunk.new.upperBound] - oldHigh
        }
        return location + shift
    }
}
