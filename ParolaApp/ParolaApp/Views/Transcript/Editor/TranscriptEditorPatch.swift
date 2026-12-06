import Foundation

/// Which paragraphs of the editor's text to replace when the transcript changes under it, so the rest stays as laid out.
enum TranscriptEditorPatch {
    /// Old paragraphs `old` give way to new paragraphs `new`.
    struct Hunk: Equatable, Sendable {
        let old: Range<Int>
        let new: Range<Int>
    }

    /// One storage replacement: `range` in the old text takes the new paragraphs `paragraphs`.
    struct Replacement: Equatable, Sendable {
        let range: NSRange
        let paragraphs: Range<Int>
    }

    /// The runs of paragraphs that differ, in order; equal paragraphs on both sides are left out.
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

    /// The hunks as storage ranges, from the paragraph starts `TranscriptEditorDocument.paragraphStarts` gives.
    nonisolated static func replacements(_ hunks: [Hunk], oldStarts: [Int]) -> [Replacement] {
        hunks.map { hunk in
            let location = oldStarts[hunk.old.lowerBound]
            return Replacement(
                range: NSRange(location: location, length: oldStarts[hunk.old.upperBound] - location),
                paragraphs: hunk.new
            )
        }
    }

    /// Where a caret at `location` in the old text sits once the hunks are applied: past a hunk it shifts by the hunk's
    /// change in length, inside one it goes to the start of that hunk's new text.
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
