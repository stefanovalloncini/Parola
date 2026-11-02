import AVFoundation
import os
import ParolaCore

protocol RecordingAudioSessioning: Sendable {
    func activate() throws
    func deactivate(keepingPlayback: Bool)
}

struct RecordingAudioSession: RecordingAudioSessioning {
    private static let held = OSAllocatedUnfairLock(initialState: false)

    /// True from `activate()` to `deactivate`, so a player doesn't take the category back mid-take.
    static var isHeld: Bool { held.withLock { $0 } }

    func activate() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP, .defaultToSpeaker])
        try session.setActive(true)
        Self.held.withLock { $0 = true }
    }

    func deactivate(keepingPlayback: Bool) {
        Self.held.withLock { $0 = false }
        guard !keepingPlayback else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
