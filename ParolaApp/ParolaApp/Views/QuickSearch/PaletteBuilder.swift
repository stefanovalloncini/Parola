import Foundation
import ParolaCore

struct PaletteInput {
    var text: String
    var answer: PaletteAnswer?
    var completions: [LibrarySearchSuggestion] = []
    var commands: [AppCommand] = []
    var recents: [String] = []
    var recentEntries: [PaletteEntryInfo] = []
    var narrowed: PaletteGroup?
    var info: (String) -> PaletteEntryInfo?
}

struct PaletteLayout: Equatable {
    var sections: [PaletteSection] = []
    var strip: [PaletteStripItem] = []
    var narrowed: PaletteGroup?

    var rows: [PaletteRow] { sections.flatMap(\.rows) }
}

/// Turns an answer, the commands and the recents into the palette's groups and rows. Pure, so the keyboard flow can be tested on stubs.
enum PaletteBuilder {
    static let rowCap = 3
    static let emptyRecentCap = 5
    private static let expandedCap: [PaletteGroup: Int] = [.recordings: 20, .someWords: 20, .transcripts: 30, .commands: 20]
    private static let expandedFacetCap = 8

    static func layout(_ input: PaletteInput) -> PaletteLayout {
        let trimmed = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return PaletteLayout(sections: emptyState(input)) }
        let parsed = LibrarySearchQuery(trimmed)
        let matching = matchingCommands(parsed, input.commands)
        let ctx = Context(input: input, parsed: parsed, matching: matching)

        var order: [PaletteGroup] = [.completions, .someWords, .recordings, .transcripts, .people, .folders, .labels, .commands, .results]
        if matching.contains(where: { fold($0.title).hasPrefix(fold(parsed.freeText)) }) {
            order.removeAll { $0 == .commands }
            order.insert(.commands, at: 1)
        }

        var strip: [PaletteStripItem] = []
        var built: [(group: PaletteGroup, expanded: [PaletteRow])] = []
        for group in order {
            let expanded = ctx.rows(for: group, expanded: true)
            guard !expanded.isEmpty else { continue }
            if group.canNarrow {
                strip.append(PaletteStripItem(group: group, title: group.title, count: ctx.stripCount(group, rows: expanded)))
            }
            built.append((group, expanded))
        }
        let narrowed = input.narrowed.flatMap { wanted in built.contains { $0.group == wanted } ? wanted : nil }
        let sections = built.compactMap { group, expanded -> PaletteSection? in
            if let narrowed, group != narrowed, group != .completions { return nil }
            let collapsed = narrowed == group ? expanded : ctx.rows(for: group, expanded: false)
            return PaletteSection(
                group: group, rows: collapsed, countLabel: ctx.countLabel(group, expanded: expanded),
                hasMore: narrowed == nil && group.canNarrow && expanded.count > collapsed.count
            )
        }
        if narrowed != nil {
            let everything = PaletteStripItem(group: nil, title: String(localized: "Everything"), count: strip.map(\.count).reduce(0, +))
            strip.insert(everything, at: 0)
        }
        return PaletteLayout(sections: sections, strip: narrowed == nil ? [] : strip, narrowed: narrowed)
    }

    // MARK: - Empty state

    private static func emptyState(_ input: PaletteInput) -> [PaletteSection] {
        var sections: [PaletteSection] = []
        let recents = input.recents.prefix(emptyRecentCap)
        if !recents.isEmpty {
            var rows = recents.map { query in
                PaletteRow(id: "recent:\(query)", kind: .recent, group: .recentSearches, title: query, symbol: "clock", action: .refill(query))
            }
            rows.append(PaletteRow(
                id: "clear", kind: .clear, group: .recentSearches, title: String(localized: "Clear Recent Searches"),
                symbol: "xmark.circle", action: .clearRecents
            ))
            sections.append(PaletteSection(group: .recentSearches, rows: rows))
        }
        let recordings = input.recentEntries.prefix(rowCap).map { info in
            PaletteRow(
                id: "rec:\(info.id)", kind: .recording, group: .recentRecordings, title: info.title, trailing: info.meta,
                symbol: "waveform", action: .open(.recording(info.id))
            )
        }
        if !recordings.isEmpty { sections.append(PaletteSection(group: .recentRecordings, rows: recordings)) }
        let commands = CommandRegistry.emptyStateIDs.compactMap { id in input.commands.first { $0.id == id } }.map(commandRow)
        if !commands.isEmpty { sections.append(PaletteSection(group: .commands, rows: commands)) }
        return sections
    }

    // MARK: - Typed

    private struct Context {
        let input: PaletteInput
        let parsed: LibrarySearchQuery
        let matching: [AppCommand]

        var answer: PaletteAnswer? { input.answer }
        var words: [String] { PaletteBuilder.queryWords(parsed) }

        func cap(_ group: PaletteGroup, expanded: Bool) -> Int {
            guard expanded else { return PaletteBuilder.rowCap }
            return PaletteBuilder.expandedCap[group] ?? PaletteBuilder.expandedFacetCap
        }

        func rows(for group: PaletteGroup, expanded: Bool) -> [PaletteRow] {
            let limit = cap(group, expanded: expanded)
            switch group {
            case .completions: return input.completions.map(PaletteBuilder.completionRow)
            case .someWords: return Array(partialRows().prefix(limit))
            case .recordings: return Array(recordingRows().prefix(limit))
            case .transcripts: return Array(transcriptRows(expanded: expanded).prefix(limit))
            case .people: return Array(facetRows(answer?.people ?? [], group: .people, kind: .person, symbol: "person").prefix(limit))
            case .folders: return Array(facetRows(answer?.folders ?? [], group: .folders, kind: .folder, symbol: "folder").prefix(limit))
            case .labels: return Array(facetRows(answer?.labels ?? [], group: .labels, kind: .label, symbol: "tag").prefix(limit))
            case .commands: return Array(commandRows().prefix(limit))
            case .results: return resultsRow().map { [$0] } ?? []
            case .recentSearches, .recentRecordings: return []
            }
        }

        private func info(_ entry: CoreSearchResults.Entry) -> PaletteEntryInfo? { input.info(entry.entryID) }

        private func partialRows() -> [PaletteRow] {
            guard let answer, answer.isPartial else { return [] }
            return answer.entries.compactMap { entry in
                info(entry).map { PaletteBuilder.recordingRow(entry, $0, group: .someWords, idPrefix: "some") }
            }
        }

        private func recordingRows() -> [PaletteRow] {
            guard let answer, !answer.isPartial else { return [] }
            let shown = answer.hasText ? answer.entries.filter(\.titleMatch) : answer.entries
            return shown.compactMap { entry in
                info(entry).map { PaletteBuilder.recordingRow(entry, $0, group: .recordings, idPrefix: "rec") }
            }
        }

        private func transcriptRows(expanded: Bool) -> [PaletteRow] {
            guard let answer, !answer.isPartial, answer.hasText else { return [] }
            var rows: [PaletteRow] = []
            for entry in answer.entries where entry.inTranscript && !entry.hits.isEmpty {
                guard let info = info(entry) else { continue }
                let hits = expanded ? entry.hits : Array(entry.hits.prefix(1))
                for (position, hit) in hits.enumerated() {
                    let more = position == 0 ? entry.hitCount - 1 : 0
                    rows.append(PaletteBuilder.hitRow(hit, entry: entry, info: info, moreHits: more))
                }
            }
            return rows
        }

        private func facetRows(_ suggestions: [LibrarySearchSuggestion], group: PaletteGroup, kind: PaletteRow.Kind, symbol: String) -> [PaletteRow] {
            suggestions.map { suggestion in
                let target: PaletteTarget = switch kind {
                case .person: .person(suggestion.token.value)
                case .folder: .folder(suggestion.token.value)
                default: .label(suggestion.token.value)
                }
                return PaletteRow(
                    id: "\(kind):\(suggestion.token.value)", kind: kind, group: group, title: suggestion.name,
                    highlights: PaletteBuilder.highlights(of: words, in: suggestion.name), subtitle: suggestion.detail,
                    trailing: String(localized: "\(suggestion.recordingCount) recordings"), symbol: symbol, action: .open(target)
                )
            }
        }

        private func commandRows() -> [PaletteRow] {
            if !matching.isEmpty {
                return matching.map { command in
                    var row = PaletteBuilder.commandRow(command)
                    row.highlights = PaletteBuilder.highlights(of: words, in: command.title)
                    return row
                }
            }
            guard let top = topEntryID else { return [] }
            return [
                PaletteRow(
                    id: "top:window", kind: .command, group: .commands, title: String(localized: "Open in New Window"),
                    shortcut: ["⌘", "↩"], symbol: "macwindow", action: .open(.recording(top), forcing: .newWindow)
                ),
                PaletteRow(
                    id: "top:reveal", kind: .command, group: .commands, title: String(localized: "Reveal in Library"),
                    shortcut: ["⌥", "↩"], symbol: "books.vertical", action: .open(.recording(top), forcing: .reveal)
                ),
                PaletteRow(
                    id: "top:export", kind: .command, group: .commands, title: String(localized: "Export…"),
                    shortcut: ["⇧", "⌘", "E"], symbol: "square.and.arrow.up", action: .open(.exportRecording(top))
                ),
            ]
        }

        private var topEntryID: String? { answer?.entries.first?.entryID }

        private func resultsRow() -> PaletteRow? {
            guard let answer, answer.recordingCount > 0 else { return nil }
            let text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = answer.recordingCount == 1
                ? String(localized: "See the result for “\(text)”")
                : String(localized: "See all \(answer.recordingCount) results for “\(text)”")
            return PaletteRow(
                id: "all", kind: .results, group: .results, title: title, symbol: "magnifyingglass", action: .open(.allResults(text))
            )
        }

        func countLabel(_ group: PaletteGroup, expanded: [PaletteRow]) -> String? {
            guard let answer else { return nil }
            switch group {
            case .recordings: return "\(answer.hasText ? answer.titleMatchCount : answer.recordingCount)"
            case .someWords: return "\(answer.recordingCount)"
            case .transcripts: return String(localized: "\(answer.transcriptHitCount) hits")
            case .people: return "\(answer.people.count)"
            case .folders: return "\(answer.folders.count)"
            case .labels: return "\(answer.labels.count)"
            case .commands: return matching.isEmpty ? String(localized: "on the top result") : "\(matching.count)"
            case .completions, .recentSearches, .recentRecordings, .results: return nil
            }
        }

        func stripCount(_ group: PaletteGroup, rows: [PaletteRow]) -> Int {
            guard let answer else { return rows.count }
            switch group {
            case .recordings: return answer.hasText ? answer.titleMatchCount : answer.recordingCount
            case .transcripts: return answer.transcriptHitCount
            default: return rows.count
            }
        }
    }

    // MARK: - Rows

    static func completionRow(_ suggestion: LibrarySearchSuggestion) -> PaletteRow {
        let symbol = switch suggestion.token.kind {
        case .person: "person"
        case .folder: "folder"
        case .label: "tag"
        case .lang: "globe"
        case .scope: "text.magnifyingglass"
        case .after, .before: "calendar"
        }
        return PaletteRow(
            id: "complete:\(suggestion.token.text)", kind: .completion, group: .completions, title: suggestion.token.text,
            subtitle: suggestion.detail, trailing: suggestion.recordingCount > 0 ? String(localized: "\(suggestion.recordingCount) recordings") : nil,
            symbol: symbol, action: .complete(suggestion.token)
        )
    }

    static func commandRow(_ command: AppCommand) -> PaletteRow {
        PaletteRow(
            id: "cmd:\(command.id)", kind: command.isSetting ? .setting : .command, group: .commands, title: command.title,
            shortcut: command.shortcut?.glyphs ?? [], symbol: command.symbol, isEnabled: command.isEnabled, action: .command(command.id)
        )
    }

    static func recordingRow(_ entry: CoreSearchResults.Entry, _ info: PaletteEntryInfo, group: PaletteGroup, idPrefix: String) -> PaletteRow {
        let ranges = entry.titleHighlights.map { $0.start..<($0.start + $0.length) }
        return PaletteRow(
            id: "\(idPrefix):\(entry.entryID)", kind: .recording, group: group, title: info.title,
            highlights: clamped(ranges, to: info.title.count), trailing: info.meta, symbol: "waveform",
            action: .open(.recording(entry.entryID))
        )
    }

    static func hitRow(_ hit: LibrarySearchHit, entry: CoreSearchResults.Entry, info: PaletteEntryInfo, moreHits: Int) -> PaletteRow {
        var parts = [info.title, Timecode.format(hit.seconds)]
        if moreHits > 0 { parts.append(String(localized: "\(moreHits) more hits in it")) }
        let ranges = hit.highlights.map { $0.start..<($0.start + $0.length) }
        return PaletteRow(
            id: "hit:\(entry.entryID):\(hit.segmentIndex)", kind: .hit, group: .transcripts, title: hit.snippet,
            highlights: clamped(ranges, to: hit.snippet.count), subtitle: parts.joined(separator: " · "), symbol: "text.alignleft",
            action: .open(.hit(entry.entryID, hit))
        )
    }

    // MARK: - Text

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    static func queryWords(_ parsed: LibrarySearchQuery) -> [String] {
        parsed.freeText.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func titleWords(_ title: String) -> [String] {
        fold(title).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func matchingCommands(_ parsed: LibrarySearchQuery, _ commands: [AppCommand]) -> [AppCommand] {
        guard parsed.tokens.isEmpty else { return [] }
        let words = queryWords(parsed).map(fold)
        guard !words.isEmpty else { return [] }
        let text = fold(parsed.freeText)
        let matched = commands.enumerated().filter { _, command in
            let title = titleWords(command.title)
            return words.allSatisfy { word in title.contains { $0.hasPrefix(word) } }
        }
        return matched.sorted { lhs, rhs in
            let left = fold(lhs.element.title).hasPrefix(text)
            let right = fold(rhs.element.title).hasPrefix(text)
            return left != right ? left : lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// Character ranges of `title` that start with one of the typed words, so a command or a name shows what matched.
    static func highlights(of words: [String], in title: String) -> [Range<Int>] {
        guard !words.isEmpty else { return [] }
        let folded = words.map(fold)
        var ranges: [Range<Int>] = []
        var index = 0
        var start: Int?
        var current = ""
        func close(at end: Int) {
            guard let begin = start else { return }
            let word = fold(current)
            if let match = folded.first(where: { word.hasPrefix($0) }) {
                ranges.append(begin..<min(end, begin + match.count))
            }
            start = nil
            current = ""
        }
        for character in title {
            if character.isLetter || character.isNumber {
                if start == nil { start = index }
                current.append(character)
            } else {
                close(at: index)
            }
            index += 1
        }
        close(at: index)
        return ranges
    }

    private static func clamped(_ ranges: [Range<Int>], to count: Int) -> [Range<Int>] {
        ranges.compactMap { range in
            guard range.lowerBound >= 0, range.lowerBound < count, !range.isEmpty else { return nil }
            return range.lowerBound..<min(range.upperBound, count)
        }
    }
}
