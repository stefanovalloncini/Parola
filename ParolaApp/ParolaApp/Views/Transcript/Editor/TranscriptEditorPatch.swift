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
        var prefix = 0
        while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < old.count - prefix, suffix < new.count - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        guard prefix < old.count - suffix || prefix < new.count - suffix else { return [] }
        return middleHunks(from: old[prefix..<(old.count - suffix)], to: new[prefix..<(new.count - suffix)]).map {
            Hunk(old: ($0.old.lowerBound + prefix)..<($0.old.upperBound + prefix), new: ($0.new.lowerBound + prefix)..<($0.new.upperBound + prefix))
        }
    }

    nonisolated static func visible(_ text: String) -> String {
        String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(Character.init))
    }

    private nonisolated static func middleHunks<Paragraph: Hashable>(from oldSlice: ArraySlice<Paragraph>, to newSlice: ArraySlice<Paragraph>) -> [Hunk] {
        let old = Array(oldSlice)
        let new = Array(newSlice)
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

    struct Anchor: Equatable, Sendable {
        enum After: Equatable, Sendable { case word, space, newline }

        let visible: Int
        let after: After
    }

    nonisolated static func anchor(_ caret: Int, from base: Int, in string: NSString) -> Anchor {
        var visible = 0
        for index in base..<min(caret, string.length) where !TranscriptEditorBurst.isSpace(string.character(at: index)) {
            visible += 1
        }
        guard caret > base, caret <= string.length else { return Anchor(visible: visible, after: .newline) }
        let before = string.character(at: caret - 1)
        let after: Anchor.After = before == 0x0A ? .newline : TranscriptEditorBurst.isSpace(before) ? .space : .word
        return Anchor(visible: visible, after: after)
    }

    nonisolated static func location(of anchor: Anchor, from base: Int, in string: NSString) -> Int {
        var location = base
        var seen = 0
        while location < string.length, seen < anchor.visible {
            if !TranscriptEditorBurst.isSpace(string.character(at: location)) { seen += 1 }
            location += 1
        }
        switch anchor.after {
        case .word:
            break
        case .space:
            while location < string.length, string.character(at: location) == 0x20 { location += 1 }
        case .newline:
            while location < string.length, TranscriptEditorBurst.isSpace(string.character(at: location)) { location += 1 }
        }
        return location
    }
}
