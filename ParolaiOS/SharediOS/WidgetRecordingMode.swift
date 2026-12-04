import Foundation

/// What a widget shows while a take may be running, decided from the one recording state the app keeps in the App Group.
enum WidgetRecordingMode: Equatable {
    case idle
    case running(since: Date)
    case still(elapsed: Double, isPaused: Bool)

    init(_ snapshot: RecordingShared.Snapshot) {
        guard snapshot.isRecording else {
            self = .idle
            return
        }
        if !snapshot.isPaused, let start = snapshot.timerStart {
            self = .running(since: start)
        } else {
            self = .still(elapsed: snapshot.elapsed, isPaused: snapshot.isPaused)
        }
    }
}
