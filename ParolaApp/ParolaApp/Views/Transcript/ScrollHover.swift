import SwiftUI
import ParolaCore

/// Hover for rows in a list that scrolls: the rows a scroll carries past a still pointer stay as they are, and the one it stops on lights up.
/// Between two notches of a slow wheel nothing lights either; a pointer that moves by itself is answered at once.
@MainActor
final class ScrollHover {
    enum Part {
        case card
        case speaker
    }

    private struct Spot {
        let row: TranscriptSegment.ID
        let light: (Bool) -> Void
    }

    private let rest: Duration
    private var lit: [Part: Spot] = [:]
    private var waiting: [Part: Spot] = [:]
    private var lastMove = ContinuousClock.now
    private var pointerAtLastMove: CGPoint?
    private(set) var isMoving = false

    /// Where the pointer is in the list's window.
    var pointer: () -> CGPoint? = { nil }

    init(rest: Duration = .milliseconds(500)) {
        self.rest = rest
    }

    /// The pointer is on a speaker's name, lit or not yet; a click there opens the name's popover and nothing else.
    var isOnSpeaker: Bool { lit[.speaker] != nil || waiting[.speaker] != nil }

    func scrolled() {
        lastMove = .now
        pointerAtLastMove = pointer()
        guard !isMoving else { return }
        isMoving = true
        Task { await settle() }
    }

    func report(_ inside: Bool, on part: Part, of row: TranscriptSegment.ID, light: @escaping (Bool) -> Void) {
        if inside {
            let spot = Spot(row: row, light: light)
            guard isMoving else { return arrive(at: spot, on: part) }
            waiting = waiting.filter { $0.value.row == row }
            waiting[part] = spot
            if pointerMovedByItself { lightWaiting() }
        } else {
            if waiting[part]?.row == row { waiting[part] = nil }
            if lit[part]?.row == row { leave(part) }
        }
    }

    /// The pointer is on one row at a time; a row the list dropped may never say the pointer left it.
    private func arrive(at spot: Spot, on part: Part) {
        for (other, held) in lit where held.row != spot.row { leave(other) }
        lit[part] = spot
        spot.light(true)
    }

    private func leave(_ part: Part) {
        lit.removeValue(forKey: part)?.light(false)
    }

    private func settle() async {
        while ContinuousClock.now < lastMove + rest {
            try? await Task.sleep(until: lastMove + rest, clock: .continuous)
        }
        isMoving = false
        lightWaiting()
    }

    private func lightWaiting() {
        let arrived = waiting
        waiting = [:]
        for (part, spot) in arrived { arrive(at: spot, on: part) }
    }

    private var pointerMovedByItself: Bool {
        guard let then = pointerAtLastMove, let now = pointer() else { return false }
        return hypot(now.x - then.x, now.y - then.y) > 3
    }
}
