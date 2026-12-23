import Foundation

extension MeetingSummary {
    /// What a transcript says and who says it, to tell an owner, a day or a task the model made up. Only what is surely made up
    /// comes off: in doubt a note stays as the model wrote it.
    struct Heard: Sendable {
        private struct Sentence: Sendable {
            let speaker: String
            let turn: Int
            let words: Set<String>
            /// Says that someone should do something, and not in the same breath that the speaker will.
            let leavesItToSomeone: Bool
            let isInFirstPerson: Bool
        }

        private let speakers: [String: String]
        private let sentences: [Sentence]
        private let words: Set<String>
        private let text: String
        private let sharesLanguage: Bool
        private let days: DayNames
        private let daysSaid: Set<Int>
        private var tagger: WordTagger?

        init(_ transcript: Transcript, notesIn language: String?) {
            let spoken = TextLanguageGuess.dominantLanguage(of: transcript.segments)
            let firstPerson = Self.firstPerson[spoken ?? ""] ?? []
            var speakers: [String: String] = [:]
            var sentences: [Sentence] = []
            var turn = 0
            for segment in transcript.segments {
                guard let label = Format.presentationSpeakerLabel(segment.speaker) else { continue }
                let speaker = Self.folded(label)
                speakers[speaker] = speakers[speaker] ?? label
                if let last = sentences.last, last.speaker != speaker { turn += 1 }
                for sentence in segment.text.split(whereSeparator: { ".?!".contains($0) }) {
                    let said = Self.words(in: String(sentence))
                    let someone = said.firstIndex(where: Self.anybody.contains)
                    sentences.append(Sentence(
                        speaker: speaker,
                        turn: turn,
                        words: Set(said),
                        leavesItToSomeone: someone.map { said[$0...].allSatisfy { !firstPerson.contains($0) } } ?? false,
                        isInFirstPerson: said.contains(where: firstPerson.contains)
                    ))
                }
            }
            self.speakers = speakers
            self.sentences = sentences
            text = Self.folded(transcript.segments.map(\.text).joined(separator: " "))
            words = Set(Self.words(in: text))
            sharesLanguage = language != nil && language == spoken
            days = DayNames(languages: [language, spoken, "en"].compactMap { $0 })
            daysSaid = days.mentioned(in: words)
        }

        func asking(_ tagger: WordTagger) -> Heard {
            var copy = self
            copy.tagger = tagger
            return copy
        }

        /// Whether the words before a task's colon are a person: a speaker, or a name to the system. "Urgent: call them" opens with neither.
        /// With no tagger to ask, only a speaker counts, and any other words stay in the task.
        func isPerson(_ lead: String) -> Bool {
            speakers[Self.folded(lead)] != nil || tagger?.isPerson(lead) == true
        }

        func owner(_ name: String?, of task: String) -> String? {
            guard let name = MeetingSummary.given(name) else { return nil }
            let key = Self.folded(name)
            if onlyAsks(key, for: task) { return nil }
            return speakers[key] ?? (isMadeUp(key) ? nil : name)
        }

        /// A model often gives a task to the person who said that someone should do it. Whoever goes on to take it keeps it.
        private func onlyAsks(_ speaker: String, for task: String) -> Bool {
            let about = Set(Self.words(in: task).filter { $0.count > 3 })
            let isAsk = { (sentence: Sentence) in
                sentence.speaker == speaker && sentence.leavesItToSomeone && sentence.words.intersection(about).count > 1
            }
            guard let asked = sentences.firstIndex(where: isAsk) else { return false }
            let own = sentences.indices.filter { sentences[$0].speaker == speaker && !isAsk(sentences[$0]) }
            let nextTurn = own.first { sentences[$0].turn > sentences[asked].turn }.map { sentences[$0].turn } ?? sentences[asked].turn
            let stems = Set(about.filter { $0.count > 4 }.map { $0.prefix(5) })
            return !own.contains { index in
                let sentence = sentences[index]
                let isAboutIt = sentence.words.contains { stems.contains($0.prefix(5)) }
                let comesNext = index > asked && sentence.turn <= nextTurn
                return comesNext ? sentence.isInFirstPerson || isAboutIt : sentence.isInFirstPerson && isAboutIt
            }
        }

        /// Whether nobody bears the name or says any of it. A name in another script than the speakers' can be one of theirs, spelled the notes' way.
        private func isMadeUp(_ name: String) -> Bool {
            let labels = speakers.isEmpty ? text : speakers.keys.joined()
            guard sharesLanguage, Script.used(in: labels).isSuperset(of: Script.used(in: name)), !text.contains(name) else { return false }
            let parts = Self.words(in: name)
            let telling = parts.filter { $0.count > 3 }
            let isSaid = (telling.isEmpty ? parts : telling).contains(where: words.contains)
            let isBorne = speakers.keys.flatMap(Self.words(in:)).contains { label in
                parts.contains { $0 == label || min($0.count, label.count) > 2 && ($0.hasPrefix(label) || label.hasPrefix($0)) }
            }
            return !isSaid && !isBorne
        }

        /// Only a weekday or a month can be made up for sure, when nobody names it: "3 PM", "10/03" or "EOD" may be another way to write what was said.
        func date(_ date: String?) -> String? {
            guard let date = MeetingSummary.given(date) else { return nil }
            let parts = Self.words(in: date)
            let named = days.named(by: parts)
            guard !named.isEmpty, named.isDisjoint(with: daysSaid), !Script.used(in: text).contains(.other),
                  parts.allSatisfy({ days.isName($0) || $0.first?.isNumber == true || Self.besideDays.contains($0) }),
                  text.firstMatch(of: /\d[\/.\-]\d/) == nil else { return date }
            return nil
        }

        /// Whether a short recording has nothing of a task in it: from a sound check a model makes "Confirm that the audio is clear".
        /// Languages that join words or put no spaces between them can't be compared this way.
        func saysNothing(of task: String) -> Bool {
            guard !Script.used(in: task + text).contains(.other) else { return false }
            let parts = Self.words(in: task)
            let long = parts.filter { $0.count > 4 }
            guard !long.isEmpty else { return false }
            return !parts.contains { $0.count > 3 && words.contains($0) } && !long.contains { text.contains($0.prefix(5)) }
        }

        private static let anybody: Set<String> = [
            "someone", "somebody", "anyone", "anybody", "qualcuno", "qualcun", "alguien", "quelqu", "jemand", "alguem", "iemand",
        ]
        /// Verbs too, where a language leaves the pronoun out: "ci penso", "me encargo".
        private static let firstPerson: [String: Set<String>] = [
            "en": ["i", "me"], "de": ["ich"], "nl": ["ik"], "fr": ["je", "j", "moi", "m"],
            "it": ["io", "me", "mi", "penso", "faccio", "occupo", "posso"],
            "es": ["yo", "me", "encargo", "hago", "puedo"],
            "pt": ["eu", "me", "faco", "encarrego", "posso"],
        ]
        private static let besideDays: Set<String> = [
            "by", "on", "next", "this", "before", "of", "the", "entro", "il", "la", "di", "prossimo", "prossima", "prima", "para", "antes",
            "el", "de", "del", "proximo", "proxima", "avant", "le", "prochain", "bis", "am", "nachsten", "voor", "op", "volgende", "ate", "na",
        ]

        static func folded(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }

        static func words(in text: String) -> [String] {
            folded(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
    }

    /// The weekdays and months by name in some languages, so "venerdì" and "Friday" are the same day.
    struct DayNames: Sendable {
        private let days: [String: Set<Int>]

        init(languages: [String]) {
            var days: [String: Set<Int>] = [:]
            for language in Set(languages) {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: language)
                let weekdays = [formatter.weekdaySymbols, formatter.shortWeekdaySymbols, formatter.standaloneWeekdaySymbols]
                let months = [formatter.monthSymbols, formatter.shortMonthSymbols, formatter.standaloneMonthSymbols]
                for (symbols, first) in weekdays.map({ ($0, 1) }) + months.map({ ($0, 101) }) {
                    for (index, symbol) in (symbols ?? []).enumerated() {
                        guard let name = Heard.words(in: symbol).first, name.count > 2 else { continue }
                        days[name, default: []].insert(first + index)
                    }
                }
            }
            self.days = days
        }

        func isName(_ word: String) -> Bool { days[word] != nil }

        func named(by words: [String]) -> Set<Int> {
            Set(words.flatMap { days[$0] ?? [] })
        }

        /// By their beginnings, since a language may bend the end of a name.
        func mentioned(in words: Set<String>) -> Set<Int> {
            let openings = Set(words.flatMap { [$0.prefix(3), $0.prefix(4)] })
            return Set(days.filter { openings.contains($0.key.prefix(4)) }.flatMap(\.value))
        }
    }

    enum Script: Hashable {
        case latin, greek, cyrillic, other

        static func used(in text: String) -> Set<Script> {
            var scripts: Set<Script> = []
            for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
                switch scalar.value {
                case ..<0x370, 0x1E00..<0x1F00: scripts.insert(.latin)
                case 0x370..<0x400, 0x1F00..<0x2000: scripts.insert(.greek)
                case 0x400..<0x530: scripts.insert(.cyrillic)
                default: scripts.insert(.other)
                }
            }
            return scripts
        }
    }
}
