import Foundation
import ParolaCore

extension AppModel {
    enum LinkToolsActivity: String, Sendable {
        case idle
        case settingUp
        case updating
        case removing
    }

    // MARK: - Finding the tools

    func makeLinkFetcher() -> WebLinkFetcher {
        WebLinkFetcher(features: features, locator: linkToolLocator)
    }

    func makeLinkToolsInstaller(allowsCostlyNetwork: Bool) -> LinkToolsInstaller {
        LinkToolsInstaller(folder: linkToolsFolder, network: linkToolsNetwork(allowsCostlyNetwork))
    }

    var ytDlpOrigin: YtDlpTool.Origin? { ytDlpTool?.origin }

    /// First paint: the copy a view can assume works. A test's own locator stands in for the real places.
    func locateYtDlpNow() -> YtDlpTool? {
        if let ytDlpLocator {
            return ytDlpLocator().map { path in
                YtDlpTool(
                    path: path,
                    origin: linkToolsFolder.contains(path: path) ? .parola : .system,
                    folder: linkToolsFolder
                )
            }
        }
        return linkToolLocator.locate()
    }

    func applyYtDlpTool(_ tool: YtDlpTool?) {
        if tool != ytDlpTool { ytDlpTool = tool }
        ytDlpPath = tool?.path
        ytDlpAvailable = tool != nil
        let route = tool.map { YtDlpUpdateRoute(ytDlpPath: $0.path, folder: linkToolsFolder) }
        if route != ytDlpUpdateRoute { ytDlpUpdateRoute = route }
        if tool == nil, ytDlpVersion != nil { ytDlpVersion = nil }
        if let version = tool?.version, version != ytDlpVersion { ytDlpVersion = version }
    }

    func refreshLinkToolsStatus() {
        let folder = linkToolsFolder
        linkToolsStatusTask?.cancel()
        linkToolsStatusTask = Task { [weak self] in
            let status = try? await AppModel.offMainIO(qos: .utility) { folder.status() }
            guard !Task.isCancelled, let self, let status else { return }
            if status != self.linkToolsStatus { self.linkToolsStatus = status }
        }
    }

    // MARK: - Set up, update and remove

    func setUpLinkTools() {
        guard linkToolsActivity == .idle else { return }
        runLinkTools(.settingUp) { installer, progress in
            try await installer.setUp(progress: progress)
        }
    }

    func updateLinkTools() {
        guard linkToolsActivity == .idle else { return }
        runLinkTools(.updating) { installer, progress in
            _ = try await installer.update(progress: progress)
        }
    }

    func removeLinkTools() {
        guard linkToolsActivity == .idle else { return }
        runLinkTools(.removing) { installer, _ in
            try await installer.remove()
        }
    }

    func cancelLinkTools() {
        linkToolsTask?.cancel()
    }

    /// One at a time, and a user's action first ends the daily update that may be running.
    private func runLinkTools(
        _ activity: LinkToolsActivity,
        _ work: @escaping @Sendable (LinkToolsInstaller, @escaping @Sendable (LinkToolsProgress) -> Void) async throws -> Void
    ) {
        let background = linkToolsBackgroundTask
        background?.cancel()
        linkToolsBackgroundTask = nil
        linkToolsActivity = activity
        linkToolsProgress = nil
        linkToolsFailure = nil
        linkToolsFailedDuring = nil
        ytDlpUpdateError = nil
        let installer = makeLinkToolsInstaller(allowsCostlyNetwork: true)
        let coalescer = MainActorCoalescer<LinkToolsProgress> { [weak self] progress in
            guard let self, self.linkToolsActivity == activity else { return }
            self.linkToolsProgress = progress
        }
        linkToolsTask = Task { [weak self] in
            await background?.value
            var failure: LinkToolsFailure?
            do {
                try await work(installer) { coalescer.send($0) }
            } catch is CancellationError {
            } catch let error as LinkToolsFailure {
                failure = error
            } catch {
                failure = .cannotSave(detail: error.localizedDescription)
            }
            self?.finishLinkTools(activity, failure: failure)
        }
    }

    private func finishLinkTools(_ activity: LinkToolsActivity, failure: LinkToolsFailure?) {
        linkToolsTask = nil
        linkToolsActivity = .idle
        linkToolsProgress = nil
        linkToolsFailure = failure
        linkToolsFailedDuring = failure == nil ? nil : activity
        if failure == nil {
            switch activity {
            case .updating:
                ytDlpUpdatedTo = linkToolsUpdates?.ytDlp
                linkToolsUpdates = nil
            case .removing:
                linkToolsUpdates = nil
                linkToolsUpToDate = false
            case .settingUp, .idle:
                break
            }
        }
        refreshYtDlpStatus()
    }

    // MARK: - Looking for updates

    func checkForLinkToolUpdates() {
        guard linkToolsActivity == .idle, !linkToolsChecking else { return }
        linkToolsChecking = true
        linkToolsFailure = nil
        linkToolsFailedDuring = nil
        linkToolsUpToDate = false
        let installer = makeLinkToolsInstaller(allowsCostlyNetwork: true)
        Task { [weak self] in
            var updates: LinkToolsInstaller.Updates?
            var failure: LinkToolsFailure?
            do {
                updates = try await installer.checkForUpdates()
            } catch is CancellationError {
            } catch let error as LinkToolsFailure {
                failure = error
            } catch {
                failure = .cannotSave(detail: error.localizedDescription)
            }
            guard let self else { return }
            self.linkToolsChecking = false
            self.linkToolsFailure = failure
            self.linkToolsFailedDuring = failure == nil ? nil : .updating
            if let updates {
                self.linkToolsUpdates = updates.isEmpty ? nil : updates
                self.linkToolsUpToDate = updates.isEmpty
            }
            self.refreshLinkToolsStatus()
        }
    }

    /// A failed run on Parola's copy for a reason a newer yt-dlp could fix asks GitHub for one, at most every ten minutes.
    func checkForNewerYtDlp(after failure: LinkDownloadFailure, now: Date = Date()) {
        guard case .parola? = ytDlpUpdateRoute, Self.mightBeFixedByNewerYtDlp(failure) else { return }
        if let last = lastFailureUpdateCheck, now.timeIntervalSince(last) < Self.failureUpdateCheckInterval { return }
        lastFailureUpdateCheck = now
        checkForLinkToolUpdates()
    }

    nonisolated static let failureUpdateCheckInterval: TimeInterval = 600

    nonisolated static func mightBeFixedByNewerYtDlp(_ failure: LinkDownloadFailure) -> Bool {
        switch failure.reason {
        case .refused, .noAudio, .toolFailedToStart, .toolError, .toolExited: true
        default: false
        }
    }

    /// Once a day, with the app's launch and each link run: a newer release of either tool is installed in the background, never over a hotspot or Low Data Mode.
    func updateLinkToolsIfDue() {
        guard dailyLinkToolsUpdates, features.isEnabled(.youtube), linkToolsActivity == .idle,
              linkToolsBackgroundTask == nil else { return }
        let installer = makeLinkToolsInstaller(allowsCostlyNetwork: false)
        linkToolsBackgroundTask = Task(priority: .utility) { [weak self] in
            let updated = await installer.updateIfDue()
            guard let self, !Task.isCancelled else { return }
            self.linkToolsBackgroundTask = nil
            if let updated, !updated.isEmpty { self.refreshYtDlpStatus() }
        }
    }

    // MARK: - What the views say

    /// The setup card shows this when the last set up failed; a failed update or removal shows in Links.
    var linkToolsSetupFailureMessage: String? {
        guard linkToolsFailedDuring == .settingUp, let failure = linkToolsFailure else { return nil }
        return Self.linkToolsFailureMessage(failure)
    }

    var linkToolsErrorMessage: String? {
        linkToolsFailure.map { Self.linkToolsFailureMessage($0) }
    }

    /// What the Update button offers: yt-dlp's release, else Deno's.
    var linkToolsUpdateLabel: String? {
        guard let updates = linkToolsUpdates else { return nil }
        if let tag = updates.ytDlp { return tag }
        return updates.deno.map { $0.hasPrefix("v") ? String($0.dropFirst()) : $0 }
    }

    var denoVersionText: String? {
        linkToolsStatus?.denoTag.map { $0.hasPrefix("v") ? String($0.dropFirst()) : $0 }
    }

    /// Where the yt-dlp in use came from, for its row in Links.
    var ytDlpOriginLabel: String? {
        guard let tool = ytDlpTool else { return nil }
        switch tool.origin {
        case .parola:
            return String(localized: "Parola's copy")
        case .system:
            if case .homebrew? = ytDlpUpdateRoute { return String(localized: "Homebrew") }
            return ((tool.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
        }
    }

    nonisolated static func linkToolsProgressLine(_ progress: LinkToolsProgress?, bundle: Bundle = .main) -> String {
        guard let progress else { return String(localized: "Contacting GitHub…", bundle: bundle) }
        let name = progress.tool.displayName
        switch progress.phase {
        case .checking:
            return String(localized: "Checking \(name)…", bundle: bundle)
        case .downloading:
            guard let total = progress.bytesTotal, total > 0 else {
                return String(localized: "Downloading \(name)…", bundle: bundle)
            }
            let done = String(progress.bytesDone / 1_000_000)
            let size = "\(total / 1_000_000) MB"
            return String(localized: "Downloading \(name)… \(done) of \(size)", bundle: bundle)
        }
    }

    nonisolated static func linkToolsFailureMessage(_ failure: LinkToolsFailure, bundle: Bundle = .main) -> String {
        switch failure {
        case .unreachable:
            return String(localized: "Parola couldn't reach GitHub. Check your internet connection and try again.", bundle: bundle)
        case .refused(let status?):
            return String(localized: "GitHub refused the download (HTTP \(status)). Try again later.", bundle: bundle)
        case .refused(nil):
            return String(localized: "GitHub refused the download. Try again later.", bundle: bundle)
        case .checksumMismatch(let tool):
            let name = tool.displayName
            return String(localized: "The \(name) download didn't match its published checksum, so Parola deleted it. Try again later.", bundle: bundle)
        case .doesNotRun(let tool):
            let name = tool.displayName
            return String(localized: "\(name) downloaded, but it doesn't run on this Mac.", bundle: bundle)
        case .cannotSave(let detail):
            return String(localized: "Parola couldn't change its tools folder. \(detail)", bundle: bundle)
        }
    }
}
