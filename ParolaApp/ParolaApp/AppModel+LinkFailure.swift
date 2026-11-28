import Foundation
import ParolaCore

extension AppModel {

    enum YtDlpUpdateOffer: Equatable {
        case none
        case update
        case updating
        case command(String)
        case manual
        case updated(String)
    }

    var ytDlpUpdateOffer: YtDlpUpdateOffer {
        Self.ytDlpUpdateOffer(
            for: failedLinkDownload,
            route: ytDlpUpdateRoute,
            installed: ytDlpVersion,
            updating: ytDlpUpdating || linkToolsActivity == .updating,
            now: Date(),
            newerYtDlpAvailable: linkToolsUpdates?.ytDlp != nil,
            updatedTo: ytDlpUpdatedTo
        )
    }

    nonisolated static func ytDlpUpdateOffer(
        for failure: LinkDownloadFailure?,
        route: YtDlpUpdateRoute?,
        installed: YtDlpVersion?,
        updating: Bool,
        now: Date,
        newerYtDlpAvailable: Bool = false,
        updatedTo: String? = nil
    ) -> YtDlpUpdateOffer {
        guard let failure, let route else { return .none }
        if case .parola = route, mightBeFixedByNewerYtDlp(failure) {
            if updating { return .updating }
            if let updatedTo { return .updated(updatedTo) }
            if newerYtDlpAvailable { return .update }
        }
        guard failure.ytDlpIsStale else { return .none }
        if updating { return .updating }
        if let installed, !installed.isStale(asOf: now) { return .updated(installed.text) }
        switch route {
        case .homebrew, .parola: return .update
        case .command(let command): return .command(command)
        case .manual: return .manual
        }
    }

    /// A failed run has just asked yt-dlp for its version, which is newer news than the last Settings visit.
    func noteYtDlp(from failure: LinkDownloadFailure) {
        refreshYtDlpAvailability()
        checkForNewerYtDlp(after: failure)
        guard !ytDlpUpdating else { return }
        if let version = failure.ytDlpVersion, version != ytDlpVersion { ytDlpVersion = version }
        if failure.ytDlpIsStale { ytDlpUpdateError = nil }
    }

    nonisolated static func linkFailureMessage(_ failure: LinkDownloadFailure, bundle: Bundle = .main) -> String {
        let hint = failure.ytDlpIsStale
            ? staleYtDlpSentence(failure.ytDlpVersion, worthRetrying: failure.isWorthRetrying, bundle: bundle)
            : linkFailureHint(failure.reason, bundle: bundle)
        return [linkFailureHeadline(failure, bundle: bundle), hint].compactMap { $0 }.joined(separator: " ")
    }

    private nonisolated static func linkFailureHeadline(_ failure: LinkDownloadFailure, bundle: Bundle) -> String {
        switch failure.reason {
        case .refused(let status):
            switch (failure.site, status) {
            case (let site?, let status?):
                return String(localized: "\(site) refused the download (HTTP \(status)).", bundle: bundle)
            case (let site?, nil):
                return String(localized: "\(site) refused the download.", bundle: bundle)
            case (nil, let status?):
                return String(localized: "The site refused the download (HTTP \(status)).", bundle: bundle)
            case (nil, nil):
                return String(localized: "The site refused the download.", bundle: bundle)
            }
        case .botCheck:
            guard let site = failure.site else {
                return String(localized: "The site asked to check that you're not a bot.", bundle: bundle)
            }
            return String(localized: "\(site) asked to check that you're not a bot.", bundle: bundle)
        case .unavailable(.removed):
            return String(localized: "This video can't be downloaded. It may have been removed.", bundle: bundle)
        case .unavailable(.privateVideo):
            return String(localized: "This video can't be downloaded because it's private.", bundle: bundle)
        case .unavailable(.membersOnly):
            return String(localized: "This video can't be downloaded because it's for channel members only.", bundle: bundle)
        case .unavailable(.ageRestricted):
            return String(localized: "This video can't be downloaded because it's age-restricted.", bundle: bundle)
        case .unavailable(.regionLocked):
            return String(localized: "This video can't be downloaded because it isn't available in your country.", bundle: bundle)
        case .unavailable(.blocked):
            return String(localized: "This video can't be downloaded because it's blocked on copyright grounds.", bundle: bundle)
        case .unreachable:
            guard let site = failure.site else { return String(localized: "Couldn't reach the site.", bundle: bundle) }
            return String(localized: "Couldn't reach \(site).", bundle: bundle)
        case .timedOut(let seconds):
            return String(localized: "The download didn't finish within \(seconds) seconds.", bundle: bundle)
        case .stalled(let seconds):
            return String(localized: "The download stopped making progress for \(seconds) seconds.", bundle: bundle)
        case .noCaptions:
            return String(localized: "This video has no captions. Transcribe it instead.", bundle: bundle)
        case .noAudio:
            return String(localized: "There's no audio at this link.", bundle: bundle)
        case .unsupportedLink:
            return String(localized: "Parola couldn't find audio or video at this link.", bundle: bundle)
        case .toolMissing:
            return String(localized: "Link downloads aren't set up yet.", bundle: bundle)
        case .toolFailedToStart:
            return String(localized: "Parola couldn't start yt-dlp.", bundle: bundle)
        case .needsFFmpeg:
            return String(localized: "This video came in a format Parola can't read without ffmpeg.", bundle: bundle)
        case .conversionFailed:
            return String(localized: "Parola couldn't convert this video's audio.", bundle: bundle)
        case .diskFull:
            return String(localized: "The disk is full, so Parola couldn't save the download.", bundle: bundle)
        case .toolError(let detail):
            return String(localized: "yt-dlp failed: \(detail)", bundle: bundle)
        case .toolExited(let status):
            return String(localized: "yt-dlp stopped with exit status \(status).", bundle: bundle)
        }
    }

    private nonisolated static func linkFailureHint(_ reason: LinkDownloadFailure.Reason, bundle: Bundle) -> String? {
        switch reason {
        case .refused:
            return String(localized: "Try again later.", bundle: bundle)
        case .botCheck:
            return String(localized: "Turn off a VPN or switch to another network, then try again.", bundle: bundle)
        case .diskFull:
            return String(localized: "Free up some space and try again.", bundle: bundle)
        case .unreachable, .timedOut, .stalled:
            return String(localized: "Check your internet connection and try again.", bundle: bundle)
        case .needsFFmpeg:
            return String(localized: "Install ffmpeg with Homebrew (brew install ffmpeg), or reinstall it if you already have it. Then try again.", bundle: bundle)
        default:
            return nil
        }
    }

    private nonisolated static func staleYtDlpSentence(_ version: YtDlpVersion?, worthRetrying: Bool, bundle: Bundle) -> String {
        switch (version, worthRetrying) {
        case (let version?, true):
            return String(localized: "Your yt-dlp (\(version.text)) is out of date — update it and try again.", bundle: bundle)
        case (nil, true):
            return String(localized: "Your yt-dlp is out of date — update it and try again.", bundle: bundle)
        case (let version?, false):
            return String(localized: "Your yt-dlp (\(version.text)) is also out of date.", bundle: bundle)
        case (nil, false):
            return String(localized: "Your yt-dlp is also out of date.", bundle: bundle)
        }
    }
}
