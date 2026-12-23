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

    /// Returns a copy with every speaker, and every owner of a task in the summary or the action items, rewritten through `map` in one pass.
    /// Each label is looked up once against what it was, so `["A": "B", "B": "C"]` cannot chain A into C.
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
        copy.summary = summary?.renamingOwners(targets)
        copy.actionItems = actionItems?.map { $0.renamingAssignee(targets) }
        return copy
    }

    /// The label each speaker of `earlier`, this transcript as it was before, goes by now: the one most of their lines carry. A line that
    /// is no longer there as it was counts for whoever speaks at its moment. Speakers who kept their label aren't in it.
    func speakerRenames(since earlier: Transcript) -> [String: String] {
        let byID = Dictionary(segments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var lines: [String: [String: Int]] = [:]
        for line in earlier.segments {
            guard let was = line.speaker, !was.isEmpty else { continue }
            let middle = (line.start + line.end) / 2
            let same = byID[line.id].flatMap { $0.start == line.start ? $0 : nil }
            guard let now = same ?? segments.first(where: { $0.start <= middle && middle < $0.end }) else { continue }
            let label = now.speaker.flatMap { $0.isEmpty ? nil : $0 } ?? was
            lines[was, default: [:]][label, default: 0] += 1
        }
        var renames: [String: String] = [:]
        for (was, labels) in lines {
            let most = labels.max { ($0.value, $0.key == was ? 1 : 0, $1.key) < ($1.value, $1.key == was ? 1 : 0, $0.key) }
            if let most, most.key != was { renames[was] = most.key }
        }
        return renames
    }
}

public extension Summary {
    /// The summary with the owner a task opens with, as in "Speaker 2: send the notes", rewritten through `map`.
    func renamingOwners(_ map: [String: String]) -> Summary {
        var copy = self
        copy.actionItems = actionItems.map { item in
            guard let colon = item.firstRange(of: ": "), let target = map[String(item[..<colon.lowerBound])] else { return item }
            return target + item[colon.lowerBound...]
        }
        return copy
    }
}

public extension ActionItem {
    /// The same item, its assignee rewritten through `map`.
    func renamingAssignee(_ map: [String: String]) -> ActionItem {
        guard let assignee, let target = map[assignee] else { return self }
        return ActionItem(id: id, assignee: target, task: task, dueDate: dueDate)
    }
}
