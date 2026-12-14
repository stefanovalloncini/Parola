import Foundation
import FluidAudio

/// FluidAudio loads only what Parola's own downloader put on disk and never fetches a file itself. Every load applies it.
package enum FluidAudioLocalOnly {
    package static func apply() { _ = applied }

    private static let applied: Void = {
        ModelHub.offlineMode = true
        // FluidAudio 0.18.7's AssetDownloader skips the offlineMode check (Pocket's 24-layer packs fetch voice-cloning files on every load); a file URL keeps those requests local.
        ModelRegistry.baseURL = "file:///dev/null"
    }()
}
