import Foundation

/// A part of a transcript written from its words. A trim that cuts spoken words out marks each one there is as written
/// before the trim, and writing it again clears the mark.
public enum TrimStalePart: String, Codable, Sendable, Hashable, CaseIterable {
    case summary
    case actionItems
    case chat
}

extension Transcript {
    public func isStaleAfterTrim(_ part: TrimStalePart) -> Bool {
        staleAfterTrim?.contains(part) == true
    }

    public mutating func clearStaleAfterTrim(_ part: TrimStalePart) {
        setStaleAfterTrim(part, false)
    }

    /// For an undo that puts a part back as it was, mark and all.
    public mutating func setStaleAfterTrim(_ part: TrimStalePart, _ stale: Bool) {
        var parts = Set(staleAfterTrim ?? [])
        if stale { parts.insert(part) } else { parts.remove(part) }
        let ordered = TrimStalePart.allCases.filter(parts.contains)
        staleAfterTrim = ordered.isEmpty ? nil : ordered
    }

    /// The parts a trim would mark, the ones the transcript holds now.
    var writtenParts: [TrimStalePart] {
        var parts: [TrimStalePart] = []
        if summary != nil { parts.append(.summary) }
        if actionItems?.isEmpty == false || summary?.actionItems.isEmpty == false { parts.append(.actionItems) }
        if chatHistory?.isEmpty == false { parts.append(.chat) }
        return parts
    }
}

/// What a trim does to a transcript and to the entry around it: words and lines move onto the trimmed recording's
/// time, the ones inside a cut go, and what hangs off them follows.
public enum TranscriptTrim {
    public struct Result: Sendable, Equatable {
        public var transcript: Transcript
        /// Ids of the lines that are gone.
        public var dropped: Set<Int>
        /// Ids of the lines that lost some of their words and whose text was rebuilt from the rest.
        public var retexted: Set<Int>
        /// Whether the cut removed or changed spoken words, as against silence alone.
        public var touchedSpeech: Bool
    }

    public static func apply(_ plan: TrimPlan, to transcript: Transcript) -> Result {
        var segments: [TranscriptSegment] = []
        var dropped = Set<Int>()
        var retexted = Set<Int>()
        var touched = false
        for segment in transcript.segments {
            let end = max(segment.start, segment.end)
            if let words = segment.words, !words.isEmpty {
                let mappedWords = words.map { mapped($0, plan: plan) }
                let keptWords = mappedWords.compactMap { $0 }
                guard let first = keptWords.first, let last = keptWords.last else {
                    dropped.insert(segment.id)
                    touched = true
                    continue
                }
                let span = plan.span(from: segment.start, to: end) ?? first.start..<max(first.start, last.end)
                var out = segment
                out.start = span.lowerBound
                out.end = span.upperBound
                if keptWords.count == words.count {
                    out.words = keptWords
                } else if spells(words, segment.text) {
                    touched = true
                    out.words = SegmentSurgery.reindex(keptWords, segmentID: segment.id)
                    out.text = SegmentSurgery.text(ofWordsAt: words.indices.filter { mappedWords[$0] != nil }, in: segment)
                    retexted.insert(segment.id)
                } else {
                    touched = true
                    guard midpointKept(of: segment, plan: plan) else {
                        dropped.insert(segment.id)
                        continue
                    }
                    out.words = SegmentSurgery.reindex(keptWords, segmentID: segment.id)
                }
                segments.append(out)
            } else {
                guard midpointKept(of: segment, plan: plan), let span = plan.span(from: segment.start, to: end) else {
                    dropped.insert(segment.id)
                    touched = true
                    continue
                }
                if span.upperBound - span.lowerBound < end - segment.start - 1e-9 { touched = true }
                var out = segment
                out.start = span.lowerBound
                out.end = span.upperBound
                segments.append(out)
            }
        }

        var out = transcript
        out.segments = segments
        out.durationSeconds = plan.keptDuration
        out.chapters = transcript.chapters.map { chapters($0, plan: plan) }
        out.summary?.chapters = chapters(transcript.summary?.chapters ?? [], plan: plan)
        let unmatched = dropped.union(retexted)
        if !unmatched.isEmpty {
            out.translation = transcript.translation.map { removing(unmatched, from: $0) }
            out.otherTranslations = transcript.otherTranslations.map { $0.map { removing(unmatched, from: $0) } }
        }
        if touched {
            let marked = Set(transcript.staleAfterTrim ?? []).union(transcript.writtenParts)
            let parts = TrimStalePart.allCases.filter(marked.contains)
            out.staleAfterTrim = parts.isEmpty ? nil : parts
        }
        if let timecode = transcript.mediaTimecode {
            out.mediaTimecode = plan.cutsOnlyTheEnds ? timecode + plan.leadingCut : nil
        }
        return Result(transcript: out, dropped: dropped, retexted: retexted, touchedSpeech: touched)
    }

    /// Nil when the word's middle is cut; otherwise its kept part on the trimmed time.
    private static func mapped(_ word: WordTiming, plan: TrimPlan) -> WordTiming? {
        let end = max(word.start, word.end)
        guard case .kept = plan.position(of: (word.start + end) / 2) else { return nil }
        var out = word
        out.start = plan.time(of: word.start)
        out.end = max(out.start, plan.time(of: end))
        return out
    }

    private static func midpointKept(of segment: TranscriptSegment, plan: TrimPlan) -> Bool {
        guard case .kept = plan.position(of: (segment.start + max(segment.start, segment.end)) / 2) else { return false }
        return true
    }

    /// Whether the words are the text as it reads, spaces aside, so the text can be rebuilt from the ones that are left.
    private static func spells(_ words: [WordTiming], _ text: String) -> Bool {
        words.map(\.word).joined().filter { !$0.isWhitespace } == text.filter { !$0.isWhitespace }
    }

    /// A chapter runs to the next one's start; it starts at the cut when its start is cut, and goes when all of it is.
    static func chapters(_ chapters: [Chapter], plan: TrimPlan) -> [Chapter] {
        let ordered = chapters.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
        return ordered.enumerated().compactMap { index, chapter in
            let next = ordered.dropFirst(index + 1).first { $0.start > chapter.start }?.start ?? .infinity
            guard let span = plan.span(from: chapter.start, to: next) else { return nil }
            var out = chapter
            out.start = span.lowerBound
            return out
        }
    }

    private static func removing(_ ids: Set<Int>, from translation: TranscriptTranslation) -> TranscriptTranslation {
        var out = translation
        out.segments = translation.segments.filter { !ids.contains($0.key) }
        return out
    }

    /// The flags outside the cuts, on the trimmed time.
    public static func flags(_ flags: [EntryFlag], plan: TrimPlan) -> [EntryFlag] {
        flags.compactMap { flag in
            guard case .kept(let time) = plan.position(of: flag.time) else { return nil }
            var out = flag
            out.time = time
            return out
        }
    }

    /// The lines written outside the cuts, on the trimmed time.
    public static func takeNotes(_ notes: [TakeNote], plan: TrimPlan) -> [TakeNote] {
        notes.compactMap { note in
            guard case .kept(let time) = plan.position(of: note.time) else { return nil }
            var out = note
            out.time = time
            return out
        }
    }

    public static func markers(_ markers: [TimeInterval], plan: TrimPlan) -> [TimeInterval] {
        markers.compactMap { time in
            guard case .kept(let mapped) = plan.position(of: time) else { return nil }
            return mapped
        }
    }

    /// The manifest of the trimmed entry: flags and markers on the new time, favorites and notes of the lines that are
    /// left, and only the speakers still heard.
    public static func manifest(
        _ manifest: ParolaDocument.Manifest, plan: TrimPlan, result: Result
    ) -> ParolaDocument.Manifest {
        var out = manifest
        var favorites = Set(manifest.favoriteSegments)
        var notes: [Int: String] = [:]
        var otherNotes: [String: String] = [:]
        for (key, note) in manifest.segmentNotes {
            if let id = Int(key) { notes[id] = note } else { otherNotes[key] = note }
        }
        for id in result.dropped.sorted() {
            let remap = SegmentRemap.delete(id: id)
            favorites = remap.favorites(favorites)
            notes = remap.notes(notes)
        }
        out.favoriteSegments = favorites.sorted()
        out.segmentNotes = otherNotes.merging(notes.map { (String($0.key), $0.value) }) { first, _ in first }
        let heard = Set(result.transcript.segments.flatMap { segment in
            [segment.speaker].compactMap { $0 } + (segment.words ?? []).compactMap(\.speaker)
        })
        out.speakerAssignments = manifest.speakerAssignments.filter { heard.contains($0.key) }
        out.flags = manifest.flags.map { flags($0, plan: plan) }
        out.takeNotes = manifest.takeNotes.flatMap { notes in
            let mapped = takeNotes(notes, plan: plan)
            return mapped.isEmpty ? nil : mapped
        }
        out.takeMarkers = manifest.takeMarkers.flatMap { markers in
            let mapped = Self.markers(markers, plan: plan)
            return mapped.isEmpty ? nil : mapped
        }
        out.durationSeconds = plan.keptDuration
        out.wordCount = result.transcript.wordCount
        // A line cut through its middle goes or stays whole, so the words and the sound left no longer match to the second.
        out.fullTranscriptionWords = nil
        return out
    }
}

/// What a trim would take out of an entry, counted for the sheet that asks for it.
public struct TrimImpact: Sendable, Equatable {
    public let duration: Double
    public let removedSeconds: Double
    public let lines: Int
    public let flags: Int
    /// Lines written about the recording whose moment is cut.
    public let takeNotes: Int
    public let chapters: Int
    /// The parts that would be marked as written before the trim.
    public let staleParts: [TrimStalePart]

    public init(plan: TrimPlan, transcript: Transcript, flags: [EntryFlag], takeNotes: [TakeNote] = []) {
        let result = TranscriptTrim.apply(plan, to: transcript)
        let chapterList = transcript.chapters ?? transcript.summary?.chapters ?? []
        duration = plan.duration
        removedSeconds = plan.removedSeconds
        lines = result.dropped.count
        self.flags = flags.count - TranscriptTrim.flags(flags, plan: plan).count
        self.takeNotes = takeNotes.count - TranscriptTrim.takeNotes(takeNotes, plan: plan).count
        chapters = chapterList.count - TranscriptTrim.chapters(chapterList, plan: plan).count
        staleParts = result.touchedSpeech ? transcript.writtenParts : []
    }

    public init(plan: TrimPlan, document: ParolaDocument) {
        self.init(
            plan: plan, transcript: document.transcript, flags: document.manifest.flags ?? [], takeNotes: document.manifest.takeNotes ?? []
        )
    }
}
