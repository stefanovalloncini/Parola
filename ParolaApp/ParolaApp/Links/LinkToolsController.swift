import Foundation
import ParolaCore

/// Finds the yt-dlp link runs use, and sets up, updates and removes Parola's own yt-dlp and Deno.
@MainActor
@Observable
final class LinkToolsController {
    enum Activity: String, Sendable {
        case idle
        case settingUp
        case updating
        case removing
    }

    /// What a test puts in place of the real lookup, GitHub and Homebrew's deadline; the defaults are the real ones.
    struct StandIns {
        /// Where yt-dlp is; nil looks in the real places.
        var ytDlp: (@MainActor () -> String?)?
        var network: @Sendable (_ allowsCostlyNetwork: Bool) -> any LinkToolsNetwork = { GitHubReleaseNetwork(allowsCostlyNetwork: $0) }
        var brewDeadline: Duration = YtDlpInstaller.upgradeDeadline
    }

    var ytDlpAvailable = false
    @ObservationIgnored var ytDlpPath: String?
    private var ytDlpTool: YtDlpTool?
    var ytDlpVersion: YtDlpVersion?
    var ytDlpUpdateRoute: YtDlpUpdateRoute?
    private(set) var ytDlpUpdating = false
    var ytDlpUpdateError: String?
    /// The yt-dlp release a failure banner's Update just installed, until the banner goes.
    private(set) var ytDlpUpdatedTo: String?
    private(set) var activity: Activity = .idle
    private(set) var progress: LinkToolsProgress?
    private var failure: LinkToolsFailure?
    private var failedDuring: Activity?
    private(set) var status: LinkToolsStatus?
    private(set) var updates: LinkToolsInstaller.Updates?
    private(set) var checking = false
    private(set) var upToDate = false

    @ObservationIgnored private var versionTask: Task<Void, Never>?
    @ObservationIgnored private var folderStatusTask: Task<Void, Never>?
    @ObservationIgnored private var brewTask: Task<Void, Never>?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var dailyTask: Task<Void, Never>?
    @ObservationIgnored private var lastFailureUpdateCheck: Date?

    private let locator: YtDlpLocator
    private let folder: LinkToolsFolder
    private let features: FeatureSet
    private let dailyUpdates: Bool
    private let standIns: StandIns

    init(locator: YtDlpLocator, features: FeatureSet, dailyUpdates: Bool, standIns: StandIns = StandIns()) {
        self.locator = locator
        self.folder = locator.folder
        self.features = features
        self.dailyUpdates = dailyUpdates
        self.standIns = standIns
    }

    static func make(for bootstrap: AppBootstrap, features: FeatureSet) -> LinkToolsController {
        let folder = bootstrap.linkToolsFolder
        let sideEffects = bootstrap.sideEffects.subtracting(features.excludedSideEffects(mode: bootstrap.mode))
        return LinkToolsController(
            locator: bootstrap.parolaOnlyLinkTools ? .parolaOnly(folder: folder) : YtDlpLocator(folder: folder),
            features: features,
            dailyUpdates: sideEffects.contains(.refreshYtDlp) || (bootstrap.parolaOnlyLinkTools && features.isEnabled(.youtube)),
            standIns: bootstrap.linkToolsStandIns ?? StandIns()
        )
    }

    // MARK: - Finding yt-dlp

    var ytDlpIsStale: Bool {
        ytDlpVersion?.isStale(asOf: Date()) ?? false
    }

    var ytDlpOrigin: YtDlpTool.Origin? { ytDlpTool?.origin }

    func makeFetcher() -> WebLinkFetcher {
        WebLinkFetcher(features: features, locator: locator)
    }

    func refreshYtDlpAvailability() {
        applyYtDlpTool(locateYtDlpNow())
    }

    /// Availability plus `yt-dlp --version`, which costs a Python start-up, so only the Links pane asks for it.
    @discardableResult
    func refreshYtDlpStatus() -> Task<Void, Never> {
        refreshYtDlpAvailability()
        let folderRead = readFolderStatus()
        let versionCheck = checkYtDlpVersion()
        return Task {
            await folderRead.value
            await versionCheck?.value
        }
    }

    private func checkYtDlpVersion() -> Task<Void, Never>? {
        guard !ytDlpUpdating, activity == .idle else { return nil }
        versionTask?.cancel()
        guard standIns.ytDlp == nil else {
            guard let path = ytDlpPath else { return nil }
            let task = Task { [weak self] in
                let version = await YtDlpVersion.installed(at: path)
                guard !Task.isCancelled, let self, !self.ytDlpUpdating else { return }
                if version != self.ytDlpVersion { self.ytDlpVersion = version }
                if let version, !version.isStale(asOf: Date()), self.ytDlpUpdateError != nil { self.ytDlpUpdateError = nil }
            }
            versionTask = task
            return task
        }
        let locator = locator
        let task = Task { [weak self] in
            let tool = await locator.locateWorking()
            guard !Task.isCancelled, let self, !self.ytDlpUpdating, self.activity == .idle else { return }
            self.applyYtDlpTool(tool)
            if let version = tool?.version, !version.isStale(asOf: Date()), self.ytDlpUpdateError != nil {
                self.ytDlpUpdateError = nil
            }
        }
        versionTask = task
        return task
    }

    /// First paint: the copy a view can assume works. A test's own locator stands in for the real places.
    private func locateYtDlpNow() -> YtDlpTool? {
        if let ytDlp = standIns.ytDlp {
            return ytDlp().map { path in
                YtDlpTool(path: path, origin: folder.contains(path: path) ? .parola : .system, folder: folder)
            }
        }
        return locator.locate()
    }

    private func applyYtDlpTool(_ tool: YtDlpTool?) {
        if tool != ytDlpTool { ytDlpTool = tool }
        ytDlpPath = tool?.path
        ytDlpAvailable = tool != nil
        let route = tool.map { YtDlpUpdateRoute(ytDlpPath: $0.path, folder: folder) }
        if route != ytDlpUpdateRoute { ytDlpUpdateRoute = route }
        if tool == nil, ytDlpVersion != nil { ytDlpVersion = nil }
        if let version = tool?.version, version != ytDlpVersion { ytDlpVersion = version }
    }

    @discardableResult
    private func readFolderStatus() -> Task<Void, Never> {
        let folder = folder
        folderStatusTask?.cancel()
        let task = Task { [weak self] in
            let status = try? await OffMain.io(qos: .utility) { folder.status() }
            guard !Task.isCancelled, let self, let status else { return }
            if status != self.status { self.status = status }
        }
        folderStatusTask = task
        return task
    }

    /// A failed run has just asked yt-dlp for its version, which is newer news than the last Settings visit.
    func noteYtDlp(from failure: LinkDownloadFailure) {
        refreshYtDlpAvailability()
        checkForNewerYtDlp(after: failure)
        guard !ytDlpUpdating else { return }
        if let version = failure.ytDlpVersion, version != ytDlpVersion { ytDlpVersion = version }
        if failure.ytDlpIsStale { ytDlpUpdateError = nil }
    }

    func forgetYtDlpUpdatedTo() {
        if ytDlpUpdatedTo != nil { ytDlpUpdatedTo = nil }
    }

    // MARK: - Updating yt-dlp

    /// Update yt-dlp the way its copy updates: with Homebrew, or in Settings › Files and Links › Links for Parola's own.
    @discardableResult
    func updateYtDlp() -> Task<Void, Never>? {
        switch ytDlpUpdateRoute {
        case .homebrew?: return updateYtDlpViaBrew()
        case .parola?: return update()
        case .command?, .manual?, nil: return nil
        }
    }

    @discardableResult
    func updateYtDlpViaBrew() -> Task<Void, Never>? {
        guard !ytDlpUpdating, case .homebrew(let brew)? = ytDlpUpdateRoute else { return nil }
        ytDlpUpdating = true
        ytDlpUpdateError = nil
        versionTask?.cancel()
        let deadline = standIns.brewDeadline
        let task = Task { [weak self] in
            let outcome = await YtDlpInstaller.upgrade(formula: "yt-dlp", brewPath: brew, deadline: deadline)
            guard let self else { return }
            guard outcome != .cancelled else {
                self.brewTask = nil
                self.ytDlpUpdating = false
                await self.refreshYtDlpStatus().value
                return
            }
            self.refreshYtDlpAvailability()
            var version: YtDlpVersion?
            if let path = self.ytDlpPath { version = await YtDlpVersion.installed(at: path) }
            self.brewTask = nil
            self.ytDlpVersion = version
            self.ytDlpUpdating = false
            self.ytDlpUpdateError = self.ytDlpUpdateProblem(after: outcome, deadline: deadline)
        }
        brewTask = task
        return task
    }

    private func ytDlpUpdateProblem(after outcome: YtDlpInstaller.Outcome, deadline: Duration) -> String? {
        switch outcome {
        case .success where !ytDlpAvailable:
            return String(localized: "Homebrew finished, but yt-dlp still isn't on the expected path.")
        case .success where ytDlpVersion == nil:
            return String(localized: "Homebrew finished, but Parola couldn't read yt-dlp's version.")
        case .success where ytDlpIsStale:
            return String(localized: "Homebrew finished, but yt-dlp is still out of date.")
        case .success, .cancelled:
            return nil
        case .failure(let message):
            return message
        case .timedOut:
            return Self.ytDlpUpdateTimedOutMessage(deadline)
        }
    }

    func cancelYtDlpUpdate() {
        brewTask?.cancel()
        if activity == .updating { cancel() }
    }

    nonisolated static func ytDlpUpdateTimedOutMessage(_ deadline: Duration, bundle: Bundle = .main) -> String {
        let minutes = Int(deadline.components.seconds / 60)
        return String(localized: "Homebrew didn't finish within \(minutes) minutes, so Parola stopped the update.", bundle: bundle)
    }

    // MARK: - Set up, update and remove

    @discardableResult
    func setUp() -> Task<Void, Never>? {
        guard activity == .idle else { return nil }
        return run(.settingUp) { installer, progress in
            try await installer.setUp(progress: progress)
        }
    }

    @discardableResult
    func update() -> Task<Void, Never>? {
        guard activity == .idle else { return nil }
        return run(.updating) { installer, progress in
            _ = try await installer.update(progress: progress)
        }
    }

    @discardableResult
    func remove() -> Task<Void, Never>? {
        guard activity == .idle else { return nil }
        return run(.removing) { installer, _ in
            try await installer.remove()
        }
    }

    func cancel() {
        runTask?.cancel()
    }

    private func makeInstaller(allowsCostlyNetwork: Bool) -> LinkToolsInstaller {
        LinkToolsInstaller(folder: folder, network: standIns.network(allowsCostlyNetwork))
    }

    /// One at a time, and a user's action first ends the daily update that may be running.
    private func run(
        _ activity: Activity,
        _ work: @escaping @Sendable (LinkToolsInstaller, @escaping @Sendable (LinkToolsProgress) -> Void) async throws -> Void
    ) -> Task<Void, Never> {
        let background = dailyTask
        background?.cancel()
        dailyTask = nil
        self.activity = activity
        progress = nil
        failure = nil
        failedDuring = nil
        ytDlpUpdateError = nil
        let installer = makeInstaller(allowsCostlyNetwork: true)
        let coalescer = MainActorCoalescer<LinkToolsProgress> { [weak self] progress in
            guard let self, self.activity == activity else { return }
            self.progress = progress
        }
        let task = Task { [weak self] in
            await background?.value
            var failure: LinkToolsFailure?
            do {
                try await work(installer) { coalescer.send($0) }
            } catch is CancellationError {
            } catch let error as LinkToolsFailure {
                failure = error
            } catch {
                failure = .cannotSave(error as NSError)
            }
            await self?.finish(activity, failure: failure)
        }
        runTask = task
        return task
    }

    private func finish(_ activity: Activity, failure: LinkToolsFailure?) async {
        runTask = nil
        self.activity = .idle
        progress = nil
        self.failure = failure
        failedDuring = failure == nil ? nil : activity
        if let failure {
            ParolaLog.error(.youtube, "setting up, updating or removing the link tools failed with \(failure)")
        } else {
            switch activity {
            case .updating:
                ytDlpUpdatedTo = updates?.ytDlp
                updates = nil
            case .removing:
                updates = nil
                upToDate = false
            case .settingUp, .idle:
                break
            }
        }
        await refreshYtDlpStatus().value
    }

    // MARK: - Looking for updates

    @discardableResult
    func checkForUpdates() -> Task<Void, Never>? {
        guard activity == .idle, !checking else { return nil }
        checking = true
        failure = nil
        failedDuring = nil
        upToDate = false
        let installer = makeInstaller(allowsCostlyNetwork: true)
        return Task { [weak self] in
            var updates: LinkToolsInstaller.Updates?
            var failure: LinkToolsFailure?
            do {
                updates = try await installer.checkForUpdates()
            } catch is CancellationError {
            } catch let error as LinkToolsFailure {
                failure = error
            } catch {
                failure = .cannotSave(error as NSError)
            }
            guard let self else { return }
            self.checking = false
            self.failure = failure
            self.failedDuring = failure == nil ? nil : .updating
            if let failure { ParolaLog.error(.youtube, "looking for newer link tools failed with \(failure)") }
            if let updates {
                self.updates = updates.isEmpty ? nil : updates
                self.upToDate = updates.isEmpty
            }
            await self.readFolderStatus().value
        }
    }

    /// A failed run on Parola's copy for a reason a newer yt-dlp could fix asks GitHub for one, at most every ten minutes.
    private func checkForNewerYtDlp(after failure: LinkDownloadFailure, now: Date = Date()) {
        guard case .parola? = ytDlpUpdateRoute, Self.mightBeFixedByNewerYtDlp(failure) else { return }
        if let last = lastFailureUpdateCheck, now.timeIntervalSince(last) < Self.failureUpdateCheckInterval { return }
        lastFailureUpdateCheck = now
        checkForUpdates()
    }

    private nonisolated static let failureUpdateCheckInterval: TimeInterval = 600

    nonisolated static func mightBeFixedByNewerYtDlp(_ failure: LinkDownloadFailure) -> Bool {
        switch failure.reason {
        case .refused, .noAudio, .toolFailedToStart, .toolError, .toolExited: true
        default: false
        }
    }

    /// Once a day, with the app's launch and each link run: a newer release of either tool is installed in the background, never over a hotspot or Low Data Mode.
    @discardableResult
    func updateIfDue() -> Task<Void, Never>? {
        guard dailyUpdates, features.isEnabled(.youtube), activity == .idle, dailyTask == nil else { return nil }
        let installer = makeInstaller(allowsCostlyNetwork: false)
        let task = Task(priority: .utility) { [weak self] in
            let updated = await installer.updateIfDue()
            guard let self, !Task.isCancelled else { return }
            self.dailyTask = nil
            if let updated, !updated.isEmpty { await self.refreshYtDlpStatus().value }
        }
        dailyTask = task
        return task
    }

    // MARK: - What the views say

    /// The setup card shows this when the last set up failed; a failed update or removal shows in Links.
    var setupFailureMessage: String? {
        guard failedDuring == .settingUp, let failure else { return nil }
        return Self.failureMessage(failure)
    }

    var errorMessage: String? {
        failure.map { Self.failureMessage($0) }
    }

    /// What the Update button offers: yt-dlp's release, else Deno's.
    var updateLabel: String? {
        guard let updates else { return nil }
        if let tag = updates.ytDlp { return tag }
        return updates.deno.map { $0.hasPrefix("v") ? String($0.dropFirst()) : $0 }
    }

    var denoVersionText: String? {
        status?.denoTag.map { $0.hasPrefix("v") ? String($0.dropFirst()) : $0 }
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

    nonisolated static func progressLine(_ progress: LinkToolsProgress?, bundle: Bundle = .main) -> String {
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

    nonisolated static func failureMessage(_ failure: LinkToolsFailure, bundle: Bundle = .main) -> String {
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
        case .cannotSave(let cause):
            guard let why = FailureText.known(cause, bundle: bundle) else {
                return String(localized: "Parola couldn't change its tools folder. Try again.", bundle: bundle)
            }
            return String(localized: "Parola couldn't change its tools folder. \(why)", bundle: bundle)
        }
    }
}
