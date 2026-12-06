import Foundation

/// The characters of one segment inside one paragraph of the edited text, read back in reading order. A segment that
/// now runs across a paragraph end comes back as one run per paragraph, which splits it there; a segment whose text
/// is gone comes back with empty text, or not at all when runs on both sides of it are given.
public struct TranscriptTextRun: Sendable, Equatable {
    public var segmentID: TranscriptSegment.ID
    /// The run's characters with the space before the segment, without the paragraph's newline. A newline inside it,
    /// as a paste leaves, starts a new paragraph the way Return does.
    public var text: String
    /// Any increasing number that tells the paragraphs of one read-back apart.
    public var paragraph: Int
    /// The raw speaker label of the paragraph the run sits in.
    public var speaker: String?

    public init(segmentID: TranscriptSegment.ID, text: String, paragraph: Int, speaker: String? = nil) {
        self.segmentID = segmentID
        self.text = text
        self.paragraph = paragraph
        self.speaker = speaker
    }
}

/// Brings the segments in line with text edited as paragraphs. Changed words are re-timed with `WordRealign`; a
/// segment whose text is gone is deleted; a word left running across two segments merges them; a segment that runs
/// across a new paragraph end is split there; paragraph breaks added or removed are stored in `paragraphBreak`; and
/// in a transcript that shows speakers, a joined paragraph takes the speaker of its first segment, except on segments
/// with no speaker, which never open a turn of their own.
public enum TranscriptTextReconcile {
    public enum Notice: Sendable, Equatable {
        /// The segments merged into the first id, which is the one that remains.
        case merged([TranscriptSegment.ID])
    }

    public struct Outcome: Sendable, Equatable {
        public var segments: [TranscriptSegment]
        /// Apply in order to stars, notes and translations.
        public var remaps: [SegmentRemap]
        public var notices: [Notice]
        /// Segments, after the remaps, whose words changed, so their translations no longer match.
        public var retextedIDs: Set<TranscriptSegment.ID>
    }

    /// A walk already made up to a segment, so a long transcript is read only around the edit: `walker` is the state
    /// a walk from the first segment has just before the segment at `index`, which must come at or before every
    /// segment the runs mention.
    public struct Resume: Sendable {
        public var index: Int
        public var walker: TranscriptParagraphBuilder.Walker

        public init(index: Int, walker: TranscriptParagraphBuilder.Walker) {
            self.index = index
            self.walker = walker
        }
    }

    /// Nil when the runs change nothing. Runs must cover whole paragraphs and come in reading order; `layout` is the
    /// one the text was built with, by default speakers shown once two or more speak. A `resume` that does not fit
    /// the runs is ignored.
    public static func apply(
        segments: [TranscriptSegment],
        runs: [TranscriptTextRun],
        layout: TranscriptParagraphBuilder.Options? = nil,
        resume: Resume? = nil
    ) -> Outcome? {
        let options = layout ?? TranscriptParagraphBuilder.Options(segments: segments)
        let wanted = Set(runs.map(\.segmentID))
        var start = resume.map { min(max($0.index, 0), segments.count) } ?? 0
        var positions = Self.positions(of: wanted, in: segments, from: start)
        if start > 0, positions.count < wanted.count,
           segments[..<start].contains(where: { wanted.contains($0.id) }) {
            start = 0
            positions = Self.positions(of: wanted, in: segments, from: 0)
        }
        let walker = start > 0 ? resume?.walker ?? TranscriptParagraphBuilder.Walker(options: options)
            : TranscriptParagraphBuilder.Walker(options: options)
        let pieces = Piece.pieces(of: runs.filter { positions[$0.segmentID] != nil })
        guard let low = pieces.compactMap({ positions[$0.segmentID] }).min(),
              let high = pieces.compactMap({ positions[$0.segmentID] }).max() else { return nil }

        var edit = Edit(segments: segments, options: options, start: start)
        let followingIndex = segments[(high + 1)...].firstIndex(where: TranscriptParagraphBuilder.hasText)
        var opened = Set<TranscriptSegment.ID>()
        var probe = walker
        for segment in segments[start...(followingIndex ?? high)] where probe.next(segment) != nil {
            opened.insert(segment.id)
        }
        var piecesByID: [TranscriptSegment.ID: [Piece]] = [:]
        for piece in pieces { piecesByID[piece.segmentID, default: []].append(piece) }
        let paragraphSpeakers = Dictionary(pieces.map { ($0.paragraph, $0.speaker) }, uniquingKeysWith: { first, _ in first })

        for segment in segments[low...high] {
            edit.place(segment, pieces: piecesByID[segment.id] ?? [])
        }
        if options.showsSpeakers { edit.takeParagraphSpeakers(paragraphSpeakers) }
        edit.mergeGluedWords()
        let firstOpened = segments[low...high].first(where: TranscriptParagraphBuilder.hasText).map { opened.contains($0.id) } ?? false
        let following = followingIndex.map { segments[$0] }
        edit.storeParagraphBreaks(
            firstOpens: firstOpened,
            following: following.map { ($0.id, opened.contains($0.id)) },
            walker: walker
        )

        guard edit.segments != segments || !edit.remaps.isEmpty else { return nil }
        return Outcome(segments: edit.segments, remaps: edit.remaps, notices: edit.notices, retextedIDs: edit.retexted)
    }

    private static func positions(
        of ids: Set<TranscriptSegment.ID>, in segments: [TranscriptSegment], from start: Int
    ) -> [TranscriptSegment.ID: Int] {
        var positions: [TranscriptSegment.ID: Int] = [:]
        for index in segments.indices[start...] where ids.contains(segments[index].id) && positions[segments[index].id] == nil {
            positions[segments[index].id] = index
            if positions.count == ids.count { break }
        }
        return positions
    }

    struct Piece {
        let segmentID: TranscriptSegment.ID
        var text: String
        let paragraph: Int
        let speaker: String?
        var start = 0

        var body: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var isBlank: Bool { body.isEmpty }
        var contentStart: Int { start + text.prefix { $0.isWhitespace }.count }
        var contentEnd: Int { start + text.count - String(text.reversed()).prefix { $0.isWhitespace }.count }

        /// Numbers the paragraphs from zero, and a newline inside a run starts the next one, as Return would.
        static func pieces(of runs: [TranscriptTextRun]) -> [Piece] {
            var out: [Piece] = []
            var paragraph = -1
            var given: Int?
            var offset = 0
            for run in runs {
                if run.paragraph != given {
                    given = run.paragraph
                    paragraph += 1
                    offset = 0
                }
                for (index, line) in run.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                    if index > 0 {
                        paragraph += 1
                        offset = 0
                    }
                    let text = String(line)
                    if let last = out.last, last.segmentID == run.segmentID, last.paragraph == paragraph {
                        out[out.count - 1].text += text
                    } else {
                        out.append(Piece(segmentID: run.segmentID, text: text, paragraph: paragraph, speaker: run.speaker, start: offset))
                    }
                    offset += text.count
                }
            }
            return out
        }
    }

    private struct Placed {
        let id: TranscriptSegment.ID
        let paragraph: Int
        let contentStart: Int
        let contentEnd: Int
        let splitTail: Bool
    }

    private struct Edit {
        var segments: [TranscriptSegment]
        let options: TranscriptParagraphBuilder.Options
        var remaps: [SegmentRemap] = []
        var notices: [Notice] = []
        var retexted: Set<TranscriptSegment.ID> = []
        var placed: [Placed] = []
        let start: Int

        init(segments: [TranscriptSegment], options: TranscriptParagraphBuilder.Options, start: Int) {
            self.segments = segments
            self.options = options
            self.start = start
        }

        func position(of id: TranscriptSegment.ID) -> Int? {
            segments[min(start, segments.count)...].firstIndex { $0.id == id } ?? segments.firstIndex { $0.id == id }
        }

        mutating func place(_ segment: TranscriptSegment, pieces: [Piece]) {
            var groups: [(paragraph: Int, body: String, contentStart: Int, contentEnd: Int)] = []
            for piece in pieces where !piece.isBlank {
                if let last = groups.last, last.paragraph == piece.paragraph {
                    groups[groups.count - 1].body += " " + piece.body
                    groups[groups.count - 1].contentEnd = piece.contentEnd
                } else {
                    groups.append((piece.paragraph, piece.body, piece.contentStart, piece.contentEnd))
                }
            }
            guard !groups.isEmpty else {
                if pieces.isEmpty, !TranscriptParagraphBuilder.hasText(segment) { return }
                delete(segment.id)
                return
            }
            let joined = groups.map(\.body).joined(separator: " ")
            if let index = position(of: segment.id),
               joined != segments[index].text.trimmingCharacters(in: .whitespacesAndNewlines) {
                segments[index].retext(joined)
                retexted.insert(segment.id)
            }
            var current = segment.id
            for (offset, group) in groups.enumerated() {
                var id = current
                let isLast = offset == groups.count - 1
                if !isLast {
                    let tail = groups[(offset + 1)...].map(\.body).joined(separator: " ")
                    guard let split = split(current, head: group.body, tail: tail) else {
                        placed.append(Placed(
                            id: current, paragraph: group.paragraph, contentStart: group.contentStart,
                            contentEnd: group.contentEnd, splitTail: offset > 0
                        ))
                        return
                    }
                    id = split.firstID
                    current = split.secondID
                }
                placed.append(Placed(
                    id: id, paragraph: group.paragraph, contentStart: group.contentStart,
                    contentEnd: group.contentEnd, splitTail: offset > 0
                ))
            }
        }

        private mutating func delete(_ id: TranscriptSegment.ID) {
            guard let deleted = SegmentSurgery.delete(segments: segments, id: id) else { return }
            segments = deleted.segments
            remaps.append(deleted.remap)
            retexted.remove(id)
        }

        private mutating func split(
            _ id: TranscriptSegment.ID, head: String, tail: String
        ) -> (firstID: TranscriptSegment.ID, secondID: TranscriptSegment.ID)? {
            guard let index = position(of: id) else { return nil }
            let segment = segments[index]
            let made: SegmentSurgery.Split?
            if let words = segment.words, !words.isEmpty {
                if words.count != Self.tokenCount(segment.text) {
                    segments[index].retext(segment.text)
                }
                made = SegmentSurgery.split(segments: segments, id: id, atWordIndex: Self.tokenCount(head))
            } else {
                let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                made = SegmentSurgery.split(segments: segments, id: id, atFraction: Double(head.count) / Double(max(text.count, 1)))
            }
            guard let made, let first = made.segments.firstIndex(where: { $0.id == made.firstID }) else { return nil }
            segments = made.segments
            segments[first].text = head
            segments[first + 1].text = tail
            segments[first + 1].paragraphBreak = true
            remaps.append(made.remap)
            if retexted.remove(id) != nil {
                retexted.insert(made.firstID)
                retexted.insert(made.secondID)
            }
            return (made.firstID, made.secondID)
        }

        mutating func takeParagraphSpeakers(_ speakers: [Int: String?]) {
            for item in placed {
                guard let index = position(of: item.id), let speaker = speakers[item.paragraph] else { continue }
                let label = TranscriptParagraphRule.speakerLabel(for: speaker)
                let own = TranscriptParagraphRule.speakerLabel(for: segments[index].speaker)
                guard own != nil, own != label else { continue }
                segments[index].speaker = speaker
                if var words = segments[index].words, words.contains(where: { $0.speaker != nil }) {
                    for word in words.indices { words[word].speaker = speaker }
                    segments[index].words = words
                }
            }
        }

        mutating func mergeGluedWords() {
            var kept: [Placed] = []
            var chain: [TranscriptSegment.ID] = []
            func closeChain() {
                if chain.count > 1 { notices.append(.merged(chain)) }
                chain = []
            }
            for item in placed {
                guard let previous = kept.last,
                      previous.paragraph == item.paragraph,
                      previous.contentEnd == item.contentStart,
                      let survivor = position(of: previous.id),
                      survivor + 1 < segments.count,
                      segments[survivor + 1].id == item.id,
                      let merged = SegmentSurgery.mergeWithNext(segments: segments, id: previous.id) else {
                    closeChain()
                    kept.append(item)
                    chain = [item.id]
                    continue
                }
                let glued = segments[survivor].text.trimmingCharacters(in: .whitespacesAndNewlines)
                    + segments[survivor + 1].text.trimmingCharacters(in: .whitespacesAndNewlines)
                segments = merged.segments
                segments[survivor].retext(glued)
                remaps.append(merged.remap)
                retexted.remove(item.id)
                retexted.insert(previous.id)
                chain.append(item.id)
                kept[kept.count - 1] = Placed(
                    id: previous.id, paragraph: previous.paragraph, contentStart: previous.contentStart,
                    contentEnd: item.contentEnd, splitTail: previous.splitTail
                )
            }
            closeChain()
            placed = kept
        }

        /// Decides each placed segment's break against what the rules alone would do there, walking in order so a
        /// stored break is seen by the one-voice rule further on.
        mutating func storeParagraphBreaks(
            firstOpens: Bool, following: (id: TranscriptSegment.ID, opens: Bool)?, walker start: TranscriptParagraphBuilder.Walker
        ) {
            var wanted: [TranscriptSegment.ID: Bool] = [:]
            for (offset, item) in placed.enumerated() where !item.splitTail {
                wanted[item.id] = offset == 0 ? firstOpens : item.paragraph != placed[offset - 1].paragraph
            }
            if let following { wanted[following.id] = following.opens }
            var walker = start
            var left = wanted.count
            for index in segments.indices[min(self.start, segments.count)...] {
                guard left > 0 else { break }
                if let want = wanted[segments[index].id] {
                    left -= 1
                    var probe = walker
                    let breaks = probe.next(segments[index]) != nil
                    if want != breaks {
                        if want {
                            segments[index].paragraphBreak = true
                        } else {
                            var derived = walker
                            segments[index].paragraphBreak = derived.next(segments[index], paragraphBreak: nil) != nil ? false : nil
                        }
                    }
                }
                _ = walker.next(segments[index])
            }
        }

        static func tokenCount(_ text: String) -> Int {
            text.split(whereSeparator: \.isWhitespace).count
        }
    }
}
