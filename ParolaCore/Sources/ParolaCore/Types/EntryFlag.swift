import CryptoKit
import Foundation

/// A moment the user flagged in a recording, in seconds from its start.
public struct EntryFlag: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var time: Double
    public var label: String?

    public init(id: UUID = UUID(), time: Double, label: String? = nil) {
        self.id = id
        self.time = time
        self.label = label
    }

    /// The flags a take's recording markers stand for, one per time, each named by the label at its index when it has one.
    /// Their ids come from the markers, so two reads of one manifest agree.
    public static func fromTakeMarkers(_ markers: [TimeInterval], labels: [String?] = []) -> [EntryFlag] {
        var seen = Set<TimeInterval>()
        return markers.enumerated().compactMap { index, time in
            guard seen.insert(time).inserted else { return nil }
            let label = labels.indices.contains(index) ? labels[index]?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            return EntryFlag(id: stableID(index: index, time: time), time: time, label: label?.isEmpty == false ? label : nil)
        }
    }

    static func stableID(index: Int, time: Double) -> UUID {
        let digest = SHA256.hash(data: Data("take-marker-\(index)-\(time.bitPattern)".utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

public extension Array where Element == EntryFlag {
    /// Earliest first; flags at one time keep the order they were added in.
    func sortedByTime() -> [EntryFlag] {
        enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)
    }

    /// The first flag past `time`, leaving out one within `slack` of it.
    func next(after time: Double, slack: Double = 0.25) -> EntryFlag? {
        sortedByTime().first { $0.time > time + slack }
    }

    /// The last flag before `time`; one less than `grace` behind counts as the one being played, so the step goes past it.
    func previous(before time: Double, grace: Double = 1.5) -> EntryFlag? {
        sortedByTime().last { $0.time < time - grace }
    }
}
