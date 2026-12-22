import ActivityKit
import Foundation

struct RecordingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable {
            case starting, recording, paused, saving, saved, stopped
        }

        var phase: Phase
        /// While recording, the moment a clock started at zero would read the elapsed time now; the pauses are already taken out.
        var timerStart: Date
        var elapsed: Double
        var note: String?
        var line: String?
        /// The last few seconds of loudness, oldest first, each a bar's height out of 255.
        var levels: [UInt8]?
    }
}

enum RecordingShared {
    struct Snapshot: Equatable {
        var isRecording: Bool
        var timerStart: Date?
        var isPaused: Bool
        var elapsed: Double

        static let idle = Snapshot(isRecording: false, timerStart: nil, isPaused: false, elapsed: 0)

        init(isRecording: Bool, timerStart: Date?, isPaused: Bool, elapsed: Double) {
            self.isRecording = isRecording
            self.timerStart = timerStart
            self.isPaused = isPaused
            self.elapsed = elapsed
        }

        /// Whether a widget drawn from either shows the same, give or take a second on the clock.
        func looksLike(_ other: Snapshot) -> Bool {
            guard isRecording == other.isRecording, isPaused == other.isPaused else { return false }
            switch (timerStart, other.timerStart) {
            case (nil, nil): return abs(elapsed - other.elapsed) < 1
            case let (mine?, theirs?): return abs(mine.timeIntervalSince(theirs)) < 1
            default: return false
            }
        }

        init(_ state: RecordingActivityAttributes.ContentState) {
            switch state.phase {
            case .starting, .recording, .paused:
                self.init(
                    isRecording: true,
                    timerStart: state.phase == .recording ? state.timerStart : nil,
                    isPaused: state.phase == .paused,
                    elapsed: state.elapsed
                )
            case .saving, .saved, .stopped:
                self = .idle
            }
        }
    }

    static let appGroup = "group.app.parola.shared"
    static let controlKind = "app.parola.RecordControl"
    private static let activeKey = "recording.active"
    private static let timerStartKey = "recording.timerStart"
    private static let pausedKey = "recording.paused"
    private static let elapsedKey = "recording.elapsed"
    private static let writtenAtKey = "recording.writtenAt"
    static let refreshInterval: TimeInterval = 10 * 60

    /// When a running take whose app wrote nothing more counts as over; nil while none is running.
    static var runningUntil: Date? {
        guard let defaults = UserDefaults(suiteName: appGroup), defaults.object(forKey: timerStartKey) != nil,
              let written = defaults.object(forKey: writtenAtKey) as? Double else { return nil }
        return Date(timeIntervalSince1970: written + 2 * refreshInterval)
    }

    static var snapshot: Snapshot {
        guard let defaults = UserDefaults(suiteName: appGroup) else { return .idle }
        if let end = runningUntil, end <= Date.now { return .idle }
        let start = defaults.object(forKey: timerStartKey) as? Double
        return Snapshot(
            isRecording: defaults.bool(forKey: activeKey),
            timerStart: start.map(Date.init(timeIntervalSince1970:)),
            isPaused: defaults.bool(forKey: pausedKey),
            elapsed: defaults.double(forKey: elapsedKey)
        )
    }

    static var isRecording: Bool { snapshot.isRecording }

    static func write(_ snapshot: Snapshot) {
        guard let defaults = UserDefaults(suiteName: appGroup) else { return }
        defaults.set(snapshot.isRecording, forKey: activeKey)
        defaults.set(snapshot.isPaused, forKey: pausedKey)
        defaults.set(snapshot.elapsed, forKey: elapsedKey)
        defaults.set(Date.now.timeIntervalSince1970, forKey: writtenAtKey)
        if let start = snapshot.timerStart {
            defaults.set(start.timeIntervalSince1970, forKey: timerStartKey)
        } else {
            defaults.removeObject(forKey: timerStartKey)
        }
    }
}
