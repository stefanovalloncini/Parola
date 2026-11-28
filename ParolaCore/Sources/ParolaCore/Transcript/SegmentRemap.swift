import Foundation

/// How a segment edit moves what hangs off segment ids: the favourite stars, the notes and the translation.
public enum SegmentRemap: Equatable, Sendable {
    /// `id` split in two; the first half takes the new id `firstID` and what `id` carried, the second carries nothing.
    case split(id: Int, firstID: Int)
    /// `id` absorbed the segment `nextID` that followed it.
    case merge(id: Int, nextID: Int)
    case delete(id: Int)

    public func favorites(_ favorites: Set<Int>) -> Set<Int> {
        var out = favorites
        switch self {
        case let .split(id, firstID):
            guard out.remove(id) != nil else { return favorites }
            out.insert(firstID)
        case let .merge(id, nextID):
            let keep = out.contains(id) || out.contains(nextID)
            out.remove(nextID)
            if keep { out.insert(id) } else { out.remove(id) }
        case let .delete(id):
            out.remove(id)
        }
        return out
    }

    /// The leading half keeps the note, a merge joins both after a blank line, and a delete drops it.
    public func notes(_ notes: [Int: String]) -> [Int: String] {
        var out = notes
        switch self {
        case let .split(id, firstID):
            guard let note = out.removeValue(forKey: id) else { return notes }
            out[firstID] = note
        case let .merge(id, nextID):
            let absorbed = out.removeValue(forKey: nextID)
            switch (out[id], absorbed) {
            case let (kept?, absorbed?): out[id] = kept + "\n\n" + absorbed
            case let (nil, absorbed?): out[id] = absorbed
            default: break
            }
        case let .delete(id):
            out.removeValue(forKey: id)
        }
        return out
    }

    /// A split's second half has no translation, because no part of a translated sentence maps to half its source.
    public func translation(_ translation: TranscriptTranslation?) -> TranscriptTranslation? {
        guard var out = translation else { return nil }
        switch self {
        case let .split(id, firstID):
            guard let text = out.segments.removeValue(forKey: id) else { return translation }
            out.segments[firstID] = text
        case let .merge(id, nextID):
            out.segments = TranscriptTranslation.merging(out.segments, of: id, with: nextID)
        case let .delete(id):
            out.segments.removeValue(forKey: id)
        }
        return out
    }
}
