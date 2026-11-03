import AVFoundation
import os
import ParolaCore

protocol RecordingAudioSessioning: Sendable {
    func activate() throws
    func activate(mixingWithOthers: Bool) throws
    func deactivate(keepingPlayback: Bool)
}

extension RecordingAudioSessioning {
    func activate(mixingWithOthers: Bool) throws { try activate() }
}

struct RecordingAudioSession: RecordingAudioSessioning {
    private static let held = OSAllocatedUnfairLock(initialState: false)

    /// True from `activate()` to `deactivate`, so a player doesn't take the category back mid-take.
    static var isHeld: Bool { held.withLock { $0 } }

    func activate() throws {
        try activate(mixingWithOthers: false)
    }

    func activate(mixingWithOthers: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        var options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP, .defaultToSpeaker]
        if mixingWithOthers { options.insert(.mixWithOthers) }
        try session.setCategory(.playAndRecord, mode: .default, options: options)
        try session.setActive(true)
        Self.held.withLock { $0 = true }
    }

    func deactivate(keepingPlayback: Bool) {
        Self.held.withLock { $0 = false }
        guard !keepingPlayback else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
