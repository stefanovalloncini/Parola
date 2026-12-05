import Foundation

public enum VoiceCommands {
    private typealias Command = (phrase: String, replacement: String, language: String)

    private static let commands: [Command] = [
        ("new paragraph", "\n\n", "en"),
        ("new line", "\n", "en"),
        ("question mark", "?", "en"),
        ("exclamation mark", "!", "en"),
        ("exclamation point", "!", "en"),
        ("full stop", ".", "en"),
        ("period", ".", "en"),
        ("comma", ",", "en"),
        ("semicolon", ";", "en"),
        ("colon", ":", "en"),

        ("nuovo paragrafo", "\n\n", "it"),
        ("a capo", "\n", "it"),
        ("punto interrogativo", "?", "it"),
        ("punto di domanda", "?", "it"),
        ("punto esclamativo", "!", "it"),
        ("punto e virgola", ";", "it"),
        ("due punti", ":", "it"),
        ("punto", ".", "it"),
        ("virgola", ",", "it"),

        ("nuevo párrafo", "\n\n", "es"),
        ("nueva línea", "\n", "es"),
        ("signo de interrogación", "?", "es"),
        ("signo de exclamación", "!", "es"),
        ("signo de admiración", "!", "es"),
        ("punto y coma", ";", "es"),
        ("dos puntos", ":", "es"),
        ("punto", ".", "es"),
        ("coma", ",", "es"),

        ("nouveau paragraphe", "\n\n", "fr"),
        ("à la ligne", "\n", "fr"),
        ("nouvelle ligne", "\n", "fr"),
        ("point d'interrogation", "?", "fr"),
        ("point d'exclamation", "!", "fr"),
        ("point virgule", ";", "fr"),
        ("point-virgule", ";", "fr"),
        ("deux points", ":", "fr"),
        ("deux-points", ":", "fr"),
        ("point", ".", "fr"),
        ("virgule", ",", "fr"),

        ("neuer Absatz", "\n\n", "de"),
        ("neue Zeile", "\n", "de"),
        ("Fragezeichen", "?", "de"),
        ("Ausrufezeichen", "!", "de"),
        ("Semikolon", ";", "de"),
        ("Strichpunkt", ";", "de"),
        ("Doppelpunkt", ":", "de"),
        ("Punkt", ".", "de"),
        ("Komma", ",", "de"),
    ]

    private static let wordsByLanguage: [String: [(words: [String], replacement: String)]] = {
        var table: [String: [(words: [String], replacement: String)]] = [:]
        for command in commands {
            let words = command.phrase.split(separator: " ").map { normalized(String($0)) }
            table[command.language, default: []].append((words, command.replacement))
        }
        return table.mapValues { entries in
            entries.sorted { $0.words.count > $1.words.count }
        }
    }()

    /// Whether `language` has a command set: with nil (auto-detect) or any other language the commands are left as words.
    public static func supports(language: String?) -> Bool {
        guard let language else { return false }
        return wordsByLanguage[baseCode(language)] != nil
    }

    /// Spoken-punctuation replacement, applied only for the command set matching `language`.
    /// A nil or unsupported language applies nothing: command words are ordinary words in
    /// every other language, and auto-detect gives no basis for picking a set.
    public static func applyTo(_ text: String, language: String?) -> String {
        guard let language, let active = wordsByLanguage[baseCode(language)] else { return text }
        let tokens = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let keys = tokens.map(normalized)
        var result = ""
        var index = 0
        while index < tokens.count {
            if let (replacement, consumed) = matchAt(keys: keys, from: index, in: active) {
                let isWhitespace = replacement.allSatisfy { $0.isWhitespace || $0.isNewline }
                result = trimTrailing(result) + replacement
                if !isWhitespace, index + consumed < tokens.count {
                    result += " "
                }
                index += consumed
            } else {
                result += tokens[index]
                if index + 1 < tokens.count {
                    result += " "
                }
                index += 1
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    private static func baseCode(_ language: String) -> String {
        String(language.lowercased().prefix(2))
    }

    private static func normalized(_ word: String) -> String {
        word.replacingOccurrences(of: "\u{2019}", with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func matchAt(
        keys: [String],
        from start: Int,
        in active: [(words: [String], replacement: String)]
    ) -> (String, Int)? {
        for (words, replacement) in active {
            guard start + words.count <= keys.count else { continue }
            if keys[start..<(start + words.count)].elementsEqual(words) {
                return (replacement, words.count)
            }
        }
        return nil
    }

    private static func trimTrailing(_ value: String) -> String {
        var result = value
        while let last = result.last, last.isWhitespace || last.isNewline {
            result.removeLast()
        }
        return result
    }
}
