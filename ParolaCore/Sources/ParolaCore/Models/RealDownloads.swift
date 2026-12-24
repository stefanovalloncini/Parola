import Foundation
import os

/// Test seam, as `LiveAudioSourceFactory` has one for the microphone: once refused, no model, voice or tokenizer comes from the
/// internet. A download over a `URLSession` of the test's own still runs.
public enum RealDownloads {
    static let reason = "tests never download: install a mock transcriber or a stand-in model, or pass a URLSession of the test's own"
    private static let refused = OSAllocatedUnfairLock(initialState: false)

    public static func refuse(_ on: Bool) {
        refused.withLock { $0 = on }
    }

    /// Asked right before anything goes out for `name`; `session` is nil where the download brings its own.
    static func requireAllowed(for name: String, over session: URLSession?) throws {
        guard session == nil || session === URLSession.shared, refused.withLock({ $0 }) else { return }
        ParolaLog.error(.models, "a test reached for a real download and was refused")
        throw ParolaError.modelDownloadFailed(name, underlying: reason)
    }
}
