import Foundation

/// Puts the chapters a model wrote at the lines their titles speak of. A model copies a chapter's time from the transcript and is
/// often a line or two off, or it counts minutes up and the time belongs to no line at all.
enum ChapterLines {
    /// How many lines beside a copied time the title's own line can be.
    private static let reach = 2

    /// `segments` is what the model read. A chapter moves only when the line it opens has none of its title's words and another
    /// clearly does; one at the very start stays there.
    static func settled(_ chapters: [Chapter], on segments: [TranscriptSegment]) -> [Chapter] {
        let lines = segments.droppingBlankText()
        guard !lines.isEmpty else { return chapters }
        let times = Set(lines.map { $0.start.rounded(.down) })
        var words: [Int: [String]] = [:]
        func carried(_ title: [String], by line: Int) -> Int {
            let said = words[line] ?? telling(in: lines[line].text)
            words[line] = said
            return title.count { word in said.contains { isSame(word, $0) } }
        }
        func best(for title: [String], in range: ClosedRange<Int>) -> (lines: [Int], count: Int) {
            let found = range.map { (line: $0, count: carried(title, by: $0)) }
            guard let most = found.map(\.count).max(), most > 0, most * 2 >= title.count else { return ([], 0) }
            return (found.filter { $0.count == most }.map(\.line), most)
        }

        var out = chapters.sorted { $0.start < $1.start }
        let copied = out.map { times.contains($0.start) }
        let opened = out.map { ChapterPlacement.openingIndex(at: $0.start, in: lines) ?? lines.count - 1 }
        var placed = opened
        for index in out.indices where opened[index] > 0 {
            let title = telling(in: firstSubject(of: out[index].title))
            let line = opened[index]
            guard !title.isEmpty, carried(title, by: line) == 0 else { continue }
            if copied[index] {
                let near = best(for: title, in: max(0, line - reach)...min(lines.count - 1, line + reach)).lines
                if near.count == 1 { placed[index] = near[0] }
            } else {
                let found = best(for: title, in: 0...lines.count - 1)
                // A subject comes up again in passing or in the closing words; what many lines say is no one's subject.
                guard found.lines.count <= (found.count == title.count ? 3 : 2) else { continue }
                placed[index] = found.lines.min { abs($0 - line) < abs($1 - line) } ?? line
            }
        }
        for index in out.indices where placed[index] != opened[index] {
            let isTaken = out.indices.contains { $0 != index && placed[$0] == placed[index] }
            let keepsOrder = !copied[index] || out.indices.allSatisfy {
                $0 == index || !copied[$0] || ($0 < index) == (placed[$0] < placed[index])
            }
            if isTaken || !keepsOrder { placed[index] = opened[index] }
        }
        for index in out.indices where placed[index] != opened[index] {
            out[index] = Chapter(title: out[index].title, start: lines[placed[index]].start.rounded(.down))
        }
        return out.sorted { $0.start < $1.start }
    }

    /// "Tables and band" starts where the tables come up, so a title that joins two subjects is looked for by its first.
    private static func firstSubject(of title: String) -> String {
        guard let joint = title.firstMatch(of: /[,;:\/&+、・]|\s(?i:and|or|e|ed|o|et|ou|und|oder|y)\s/) else { return title }
        return String(title[..<joint.range.lowerBound])
    }

    /// A text's words without the ones that say nothing of its subject. Short words are left out where words have spaces between them.
    private static func telling(in text: String) -> [String] {
        var words: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { run, _, _, _ in
            guard let run else { return }
            for word in MeetingSummary.Heard.words(in: run) where isTelling(word) && !words.contains(word) { words.append(word) }
        }
        return words
    }

    static func isTelling(_ word: String) -> Bool {
        if isSpaced(word) { return word.count > 3 && !common.contains(word) }
        let isHiragana = word.unicodeScalars.allSatisfy { (0x3040..<0x30A0).contains($0.value) }
        return word.count > 1 && !isHiragana
    }

    /// One word in two forms: "tavoli" and "tavolo", "consegna" and "consegniamo", but not "contratto" and "controllo".
    private static func isSame(_ word: String, _ other: String) -> Bool {
        if word == other { return true }
        let shared = zip(word, other).prefix { $0 == $1 }.count
        let longer = max(word.count, other.count)
        guard isSpaced(word) else { return shared >= 2 && shared * 5 >= longer * 3 }
        return shared >= 4 && longer - shared <= 2 || shared >= 6 && shared * 5 >= longer * 3
    }

    private static func isSpaced(_ word: String) -> Bool {
        !MeetingSummary.Script.used(in: word).contains(.other)
    }

    private static let common = Set(WordFrequency.defaultStopWords.union(WordFrequency.italianStopWords).map(MeetingSummary.Heard.folded))
        .union([
            "fare", "fatto", "faccio", "facciamo", "andiamo", "vediamo", "oder", "eine", "einen", "einem", "einer", "nach", "uber", "unter",
            "ohne", "beim", "noch", "auch", "wenn", "wird", "sind", "haben", "para", "sobre", "desde", "hasta", "entre", "como", "esta",
            "este", "tiene", "pour", "avec", "dans", "sans", "chez", "nous", "vous", "voor", "naar", "deze", "pela", "pelo",
        ])
}
