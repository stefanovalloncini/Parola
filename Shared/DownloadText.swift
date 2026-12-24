import Foundation
import ParolaCore

/// How far a download is, in the one wording every page of both apps uses.
enum DownloadText {
    @MainActor static func line(for download: Download, bundle: Bundle = .main) -> String {
        line(
            state: download.state, fraction: download.fraction, bytes: download.bytes,
            bytesPerSecond: download.bytesPerSecond, secondsLeft: download.secondsLeft, bundle: bundle
        )
    }

    nonisolated static func line(
        state: Download.State, fraction: Double, bytes: Int64, bytesPerSecond: Double?, secondsLeft: TimeInterval?, bundle: Bundle = .main
    ) -> String {
        let held = far(Int64(fraction * Double(bytes)), of: bytes, bundle: bundle)
        switch state {
        case .waiting: return String(localized: "Waiting its turn", bundle: bundle) + " · " + held
        case .paused: return String(localized: "Paused", bundle: bundle) + " · " + held
        case .offline, .metered, .retrying: return heldUp(state, bundle: bundle) + " · " + held
        case .running:
            guard fraction > 0 || bytesPerSecond != nil else { return heldUp(.offline, bundle: bundle) + " · " + held }
            guard let bytesPerSecond, let secondsLeft, secondsLeft > 1 else { return held }
            let left = String(localized: "\(ETACalculator.format(secondsLeft)) left", bundle: bundle)
            return "\(held) · \(AppFormat.byteSize(Int64(bytesPerSecond)))/s · \(left)"
        }
    }

    /// The step of a run that waits for the speaker models; how far they are goes beside it while they come down.
    @MainActor static func speakerStep(_ download: Download, bundle: Bundle = .main) -> String {
        let step = String(localized: "Downloading the models for speaker detection", bundle: bundle)
        return download.state == .running ? step : step + " · " + heldUp(download.state, bundle: bundle)
    }

    /// What a held-up download waits for.
    nonisolated static func heldUp(_ state: Download.State, bundle: Bundle = .main) -> String {
        switch state {
        case .paused: String(localized: "Paused", bundle: bundle)
        case .metered: String(localized: "Waiting for Wi-Fi", bundle: bundle)
        case .retrying: String(localized: "Trying again in a moment", bundle: bundle)
        default: String(localized: "Waiting for the connection", bundle: bundle)
        }
    }

    nonisolated static func far(_ held: Int64, of bytes: Int64, bundle: Bundle = .main) -> String {
        guard held > 0 else { return AppFormat.byteSize(bytes) }
        return String(localized: "\(AppFormat.byteSize(held)) of \(AppFormat.byteSize(bytes))", bundle: bundle)
    }

    /// Said before the press rather than after it; nil when there is room, or the disk can't be read.
    nonisolated static func roomNote(bytes: Int64, free: Int64?, bundle: Bundle = .main) -> String? {
        guard let free, bytes > 0, free < bytes + ModelStore.spareDiskBytes else { return nil }
        return String(localized: "Not enough room. Free up \(AppFormat.byteSize(bytes + ModelStore.spareDiskBytes - free)) first.", bundle: bundle)
    }

    nonisolated static func repairNote(_ reason: IncompleteModel.Reason, bundle: Bundle = .main) -> String {
        reason == .outdated
            ? String(localized: "This version of Parola needs a newer version of it.", bundle: bundle)
            : String(localized: "Some of its files are missing or damaged.", bundle: bundle)
    }

    nonisolated static func stopped(at held: Int64, of bytes: Int64, bundle: Bundle = .main) -> String {
        String(localized: "Stopped at \(far(min(held, bytes), of: bytes, bundle: bundle))", bundle: bundle)
    }
}
