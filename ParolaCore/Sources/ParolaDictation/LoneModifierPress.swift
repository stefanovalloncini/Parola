import Foundation

/// Decides when a modifier key held on its own counts as a dictation press. A monitor feeds it what the keyboard did and carries out the outputs.
public struct LoneModifierPress: Sendable {
    /// How long the key must be held alone before push to talk and hybrid send their press.
    public static let armDelay: TimeInterval = 0.2
    /// Other input withdraws a sent press only within this long of the key going down.
    public static let commitAfter: TimeInterval = 1

    /// What the keyboard did, as the monitor reads it.
    public enum Input: Sendable, Equatable {
        /// The key went down with no other modifier held.
        case cleanKeyDown
        /// The arm timer started by `.startTimer` ran out.
        case timerFired
        /// Another key, another modifier or a mouse button went down, or the key went down with another modifier held.
        case otherInput
        case keyUp
    }

    /// What the monitor does next; a sent event carries the time the key moved, not the time it is sent.
    public enum Output: Sendable, Equatable {
        case startTimer
        case stopTimer
        case send(HotkeyEvent, at: Date)
    }

    private enum Phase {
        case idle, waiting, held, spoiled
    }

    private let mode: DictationMode
    private var phase = Phase.idle
    private var downAt = Date.distantPast

    public init(mode: DictationMode) {
        self.mode = mode
    }

    /// True when no key press is being followed, so a poll for a lost key-up can stop.
    public var isIdle: Bool { phase == .idle }

    private var usesTimer: Bool { mode != .toggle }

    /// `pressAllowed` is asked only where a press would be sent; when it says no, that press is spoiled and nothing is sent.
    public mutating func apply(_ input: Input, at time: Date, pressAllowed: () -> Bool = { true }) -> [Output] {
        switch (phase, input) {
        case (.idle, .cleanKeyDown):
            phase = .waiting
            downAt = time
            return usesTimer ? [.startTimer] : []
        case (.waiting, .timerFired) where usesTimer:
            guard pressAllowed() else {
                phase = .spoiled
                return []
            }
            phase = .held
            return [.send(.press, at: downAt)]
        case (.waiting, .keyUp):
            phase = .idle
            var outputs: [Output] = usesTimer ? [.stopTimer] : []
            if mode != .pushToTalk, pressAllowed() {
                outputs += [.send(.press, at: downAt), .send(.release, at: time)]
            }
            return outputs
        case (.waiting, .otherInput):
            phase = .spoiled
            return usesTimer ? [.stopTimer] : []
        case (.held, .keyUp):
            phase = .idle
            return [.send(.release, at: time)]
        case (.held, .otherInput):
            guard time.timeIntervalSince(downAt) < Self.commitAfter else { return [] }
            phase = .spoiled
            return [.send(.cancel, at: time)]
        case (.spoiled, .keyUp):
            phase = .idle
            return []
        default:
            return []
        }
    }
}
