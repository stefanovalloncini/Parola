import Foundation

/// Why a transcript that should have speakers has none.
public enum SpeakersSkipped: String, Codable, Hashable, Sendable {
    /// Speaker detection stopped moving on, and the run kept its transcript without it.
    case tookTooLong
    /// Speaker detection threw, and the run kept its transcript without it.
    case failed
}

public extension Transcript {
    /// Unique speaker labels in first-seen order.
    var uniqueSpeakers: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for seg in segments {
            if let speaker = seg.speaker, !speaker.isEmpty, !seen.contains(speaker) {
                seen.insert(speaker)
                ordered.append(speaker)
            }
        }
        return ordered
    }

    /// Returns a copy with every `speaker == from` rewritten to `to`, at both segment and word level.
    func renamingSpeaker(_ from: String, to newName: String) -> Transcript {
        renamingSpeakers([from: newName])
    }

    /// Returns a copy whose segments in `ids` are said by `speaker`, as are their words where those name anyone; nil leaves them with no speaker.
    func assigningSpeaker(_ speaker: String?, toSegments ids: Set<TranscriptSegment.ID>) -> Transcript {
        var copy = self
        for i in copy.segments.indices where ids.contains(copy.segments[i].id) {
            copy.segments[i].speaker = speaker
            guard var words = copy.segments[i].words, words.contains(where: { $0.speaker != nil }) else { continue }
            for j in words.indices { words[j].speaker = speaker }
            copy.segments[i].words = words
        }
        return copy
    }

    /// Returns a copy with every speaker, and every owner the summary's tasks open with, rewritten through `map` in one pass. Each label is looked
    /// up once against what it was, so `["A": "B", "B": "C"]` cannot chain A into C.
    func renamingSpeakers(_ map: [String: String]) -> Transcript {
        var targets: [String: String] = [:]
        for (from, newName) in map {
            let target = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty else { continue }
            targets[from] = target
        }
        guard !targets.isEmpty else { return self }
        var copy = self
        for i in copy.segments.indices {
            if let speaker = copy.segments[i].speaker, let target = targets[speaker] {
                copy.segments[i].speaker = target
            }
            if var words = copy.segments[i].words {
                var changed = false
                for j in words.indices {
                    guard let speaker = words[j].speaker, let target = targets[speaker] else { continue }
                    words[j].speaker = target
                    changed = true
                }
                if changed { copy.segments[i].words = words }
            }
        }
        copy.summary?.actionItems = (summary?.actionItems ?? []).map { item in
            // The owner a task opens with: "Speaker 2: send the notes".
            guard let colon = item.firstRange(of: ": "), let target = targets[String(item[..<colon.lowerBound])] else { return item }
            return target + item[colon.lowerBound...]
        }
        return copy
    }
}
