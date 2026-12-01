import Foundation

/// Moves the names given to a live meeting's speakers onto the speakers of its full pass. A name goes to the full-pass
/// speaker that spoke over at least 60 % of the time its live speaker did, with no other above 30 %; a name that does
/// not land that clearly, or that would share a speaker with another name, is left out rather than guessed.
public enum LiveSpeakerNameCarry {
    /// The least of a live speaker's time one full-pass speaker must hold for the name to move.
    public static let clearShare = 0.6
    /// The most of that time any other full-pass speaker may hold.
    public static let rivalShare = 0.3

    /// The full-pass label each name moves to. `names` are labels as the live segments carry them; `leaving` are
    /// full-pass labels that never take a name, such as your own side.
    public static func carry(
        _ names: Set<String>, from live: [TranscriptSegment], to full: [TranscriptSegment], leaving: Set<String> = []
    ) -> [String: String] {
        var claims: [String: [String]] = [:]
        for name in names {
            let spoken = live.filter { $0.speaker == name }
            let total = spoken.reduce(0) { $0 + max(0, $1.end - $1.start) }
            guard total > 0 else { continue }
            var held: [String: Double] = [:]
            for turn in spoken {
                for other in full {
                    guard let label = other.speaker, !label.isEmpty else { continue }
                    let overlap = min(turn.end, other.end) - max(turn.start, other.start)
                    if overlap > 0 { held[label, default: 0] += overlap }
                }
            }
            let ranked = held.sorted { $0.value > $1.value }
            guard let best = ranked.first, best.value / total >= clearShare,
                  ranked.dropFirst().first.map({ $0.value / total <= rivalShare }) ?? true,
                  !leaving.contains(best.key) else { continue }
            claims[best.key, default: []].append(name)
        }
        return claims.compactMapValues { $0.count == 1 ? $0[0] : nil }
    }
}
