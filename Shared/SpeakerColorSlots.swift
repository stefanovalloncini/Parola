import Foundation

/// Which palette slot each speaker label wears in one transcript: the person's own where the label is assigned, the first free slot in contrast order otherwise.
enum SpeakerColorSlots {
    static let contrastOrder = [0, 1, 3, 6, 5, 2, 4]

    /// `labels` run in order of first appearance and `assigned` holds the colour index of every label that has a person. A label past the seventh free slot is left out; the caller hashes it.
    static func indices(labels: [String], assigned: [String: Int]) -> [String: Int] {
        var taken = Set(labels.compactMap { assigned[$0] })
        var indices: [String: Int] = [:]
        for label in labels {
            if let own = assigned[label] {
                indices[label] = own
            } else if let slot = contrastOrder.first(where: { !taken.contains($0) }) {
                taken.insert(slot)
                indices[label] = slot
            }
        }
        return indices
    }
}
