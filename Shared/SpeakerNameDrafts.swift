import Foundation

/// What the Speakers sheet writes on Done: the names typed for the speakers, and the speakers folded into another.
struct SpeakerNameDrafts: Equatable {
    private(set) var typed: [String: String] = [:]
    private var folded: [String: String] = [:]

    var merged: Set<String> { Set(folded.keys) }

    func name(of speaker: String) -> String {
        typed[speaker] ?? speaker
    }

    mutating func rename(_ speaker: String, to name: String) {
        typed[speaker] = name
    }

    mutating func merge(_ speaker: String, into other: String) {
        guard keeper(of: other) != speaker else { return }
        folded[speaker] = other
    }

    mutating func keepSeparate(_ speaker: String) {
        folded[speaker] = nil
    }

    /// The speaker who stays once every merge is made, and the name they will carry.
    func outcome(of speaker: String) -> (speaker: String, name: String) {
        let keeper = keeper(of: speaker)
        let name = name(of: keeper).trimmingCharacters(in: .whitespacesAndNewlines)
        return (keeper, name.isEmpty ? keeper : name)
    }

    /// Every label that changes, with the name it ends up under: a merged one takes its keeper's, typed before or after the merge.
    var renames: [String: String] {
        var renames: [String: String] = [:]
        for speaker in Set(typed.keys).union(folded.keys) {
            let name = outcome(of: speaker).name
            if name != speaker { renames[speaker] = name }
        }
        return renames
    }

    private func keeper(of speaker: String) -> String {
        var keeper = speaker
        while let next = folded[keeper] { keeper = next }
        return keeper
    }
}
