import Foundation

/// The action items of a recording read in parts, where one part often lists what another already has.
enum RepeatedTasks {
    /// Every task once, in the order they came. Two are one only when their words are the same, or one has all of the other's in
    /// order and adds to them in one place; the fuller one stays, with the name and the date of either.
    static func merged(_ items: [String]) -> [String] {
        var out: [Item] = []
        for item in items.map(Item.init) where !item.task.isEmpty {
            if let index = out.firstIndex(where: { item.repeats($0) }) {
                out[index] = out[index].completed(by: item)
            } else if let index = out.firstIndex(where: { $0.repeats(item) }) {
                out[index] = item.completed(by: out[index])
            } else {
                out.append(item)
            }
        }
        return out.map(\.text)
    }

    /// "Anna: send the budget (Friday)" in its three parts.
    private struct Item {
        var owner: String?
        var task: String
        var note: String?
        private let words: [String]

        init(_ line: String) {
            var rest = line.trimmingCharacters(in: .whitespacesAndNewlines)[...]
            if rest.last == ")", let open = rest.lastIndex(of: "("), open > rest.startIndex {
                note = String(rest[open...])
                rest = rest[..<open]
            }
            if let colon = rest.firstRange(of: ": "), rest[..<colon.lowerBound].split(separator: " ").count <= 3 {
                owner = String(rest[..<colon.lowerBound])
                rest = rest[colon.upperBound...]
            }
            task = rest.trimmingCharacters(in: .whitespaces)
            words = MeetingSummary.Heard.words(in: task).filter { !RepeatedTasks.articles.contains($0) }
        }

        var text: String {
            (owner.map { "\($0): " } ?? "") + task + (note.map { " \($0)" } ?? "")
        }

        func completed(by other: Item) -> Item {
            var whole = self
            whole.owner = owner ?? other.owner
            whole.note = note ?? other.note
            return whole
        }

        /// Whether `fuller` says all that this one says.
        func repeats(_ fuller: Item) -> Bool {
            guard agree(owner, fuller.owner), agree(note, fuller.note) else { return false }
            if words == fuller.words { return !words.isEmpty || task == fuller.task }
            // "Send the report" could be another report, so a short task only repeats one in the same words.
            guard words.count < fuller.words.count, words.count(where: ChapterLines.isTelling) >= 3 else { return false }
            let opening = zip(words, fuller.words).prefix { $0 == $1 }.count
            let added = fuller.words.count - words.count
            guard opening > 0, Array(words[opening...]) == Array(fuller.words[(opening + added)...]) else { return false }
            return RepeatedTasks.turning.isDisjoint(with: fuller.words[opening..<(opening + added)])
        }

        private func agree(_ one: String?, _ other: String?) -> Bool {
            guard let one, let other else { return true }
            return MeetingSummary.Heard.folded(one) == MeetingSummary.Heard.folded(other)
        }
    }

    private static let articles: Set<String> = [
        "the", "a", "an", "of", "for", "il", "lo", "la", "i", "gli", "le", "l", "un", "uno", "una", "di", "d", "del", "dello", "della", "dell",
        "dei", "degli", "delle", "per", "el", "los", "las", "unos", "unas", "de", "les", "une", "des", "du", "pour", "para", "der", "die",
        "das", "den", "dem", "ein", "eine", "einen", "einem", "einer", "fur", "os", "as", "um", "uma", "het", "een",
    ]

    /// Words that make a longer task another one: "without the annex", "and call Marco".
    private static let turning: Set<String> = [
        "not", "don", "doesn", "no", "never", "without", "from", "and", "or", "then", "non", "mai", "senza", "da", "dal", "dalla", "dallo", "dall",
        "dai", "dalle", "e", "ed", "o", "oppure", "poi", "nunca", "sin", "desde", "y", "u", "pas", "jamais", "sans", "et", "ou", "puis",
        "nicht", "nie", "kein", "keine", "keinen", "ohne", "von", "vom", "aus", "und", "oder", "dann", "nao", "nem", "sem", "niet", "geen",
        "zonder", "en",
    ]
}
