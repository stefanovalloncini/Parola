#if os(macOS)
import Foundation

/// How far a setup or an update has got.
public struct LinkToolsProgress: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case downloading
        /// The download is whole; its checksum, its unpacking and its first start follow.
        case checking
    }

    public var tool: LinkTool
    public var phase: Phase
    public var bytesDone: Int64
    public var bytesTotal: Int64?
    /// This download's place among the ones of the run.
    public var step: Int
    public var steps: Int

    public init(tool: LinkTool, bytesDone: Int64, bytesTotal: Int64?, step: Int, steps: Int, phase: Phase = .downloading) {
        self.tool = tool
        self.phase = phase
        self.bytesDone = bytesDone
        self.bytesTotal = bytesTotal
        self.step = step
        self.steps = steps
    }

    /// Across every download of the run, once the size of the current one is known.
    public var fraction: Double? {
        guard let bytesTotal, bytesTotal > 0, steps > 0 else { return nil }
        return (Double(step) + min(1, Double(bytesDone) / Double(bytesTotal))) / Double(steps)
    }
}

/// Downloads yt-dlp and Deno from their GitHub releases into the Tools folder, and keeps them current.
///
/// Every download is checked against its release's published SHA-256 before anything else happens to it, and a tool
/// replaces the old copy only after the new one has started: the old one is renamed aside, the new one renamed in and the
/// old one deleted. A failure or a cancel leaves the old copy and its `tools.json` entry as they were.
public actor LinkToolsInstaller {
    /// The tags worth installing over what is there.
    public struct Updates: Sendable, Equatable {
        public var ytDlp: String?
        public var deno: String?

        public init(ytDlp: String? = nil, deno: String? = nil) {
            self.ytDlp = ytDlp
            self.deno = deno
        }

        public var isEmpty: Bool { ytDlp == nil && deno == nil }

        public var count: Int { (ytDlp == nil ? 0 : 1) + (deno == nil ? 0 : 1) }

        public subscript(tool: LinkTool) -> String? {
            get { tool == .ytDlp ? ytDlp : deno }
            set { if tool == .ytDlp { ytDlp = newValue } else { deno = newValue } }
        }
    }

    private let folder: LinkToolsFolder
    private let network: any LinkToolsNetwork
    private let probeBudget: Duration
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date

    /// `probeBudget` is for a tool's first start: a PyInstaller build unpacks itself then.
    public init(
        folder: LinkToolsFolder = .standard,
        network: any LinkToolsNetwork = GitHubReleaseNetwork(),
        probeBudget: Duration = .seconds(30),
        clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.folder = folder
        self.network = network
        self.probeBudget = probeBudget
        self.clock = clock
        self.now = now
    }

    /// Installs what is missing or no longer matches `tools.json`, and leaves a tool that checks out alone.
    public func setUp(progress: @escaping @Sendable (LinkToolsProgress) -> Void = { _ in }) async throws {
        folder.removeLeftoverStaging()
        var needed: [LinkTool] = []
        for tool in LinkTool.allCases {
            if try await !isIntact(tool) { needed.append(tool) }
        }
        for (index, tool) in needed.enumerated() {
            let tag = try await latestTag(of: tool)
            try await install(tool, tag: tag, step: index, of: needed.count, progress: progress)
        }
    }

    /// Asks GitHub for the latest releases and notes the check in `tools.json`.
    public func checkForUpdates() async throws -> Updates {
        let updates = try await findUpdates()
        recordCheck()
        return updates
    }

    /// Installs the releases `checkForUpdates` would offer, and returns what it installed.
    @discardableResult
    public func update(progress: @escaping @Sendable (LinkToolsProgress) -> Void = { _ in }) async throws -> Updates {
        folder.removeLeftoverStaging()
        let updates = try await findUpdates()
        let tools = LinkTool.allCases.filter { updates[$0] != nil }
        for (index, tool) in tools.enumerated() {
            guard let tag = updates[tool] else { continue }
            try await install(tool, tag: tag, step: index, of: tools.count, progress: progress)
        }
        if updates.isEmpty { recordCheck() }
        return updates
    }

    /// The daily update, for a complete copy whose last check is older than `interval`. A failure is only logged, and the
    /// check is noted either way. Nil when nothing was due.
    @discardableResult
    public func updateIfDue(every interval: TimeInterval = 86_400) async -> Updates? {
        let status = folder.status()
        guard status.isComplete else { return nil }
        if let last = status.lastCheck, now().timeIntervalSince(last) < interval { return nil }
        do {
            let installed = try await update()
            ParolaLog.notice(.youtube, "the daily check installed \(installed.count) newer releases")
            return installed
        } catch {
            if isCancellation(error) { return nil }
            if let failure = error as? LinkToolsFailure {
                ParolaLog.notice(.youtube, "the daily check failed with \(failure)")
            } else {
                ParolaLog.notice(.youtube, "the daily check failed", [.error: .error(error)])
            }
            recordCheck()
            return nil
        }
    }

    public func remove() throws {
        try folder.removeEverything()
    }

    // MARK: - Install

    private func install(
        _ tool: LinkTool, tag: String, step: Int, of steps: Int, progress: @escaping @Sendable (LinkToolsProgress) -> Void
    ) async throws {
        try Task.checkCancellation()
        let release = tool.release
        let staging: URL
        do {
            try FileManager.default.createDirectory(at: folder.root, withIntermediateDirectories: true)
            staging = try folder.makeStagingFolder()
        } catch {
            throw LinkToolsFailure.cannotSave(detail: error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: staging) }

        let sumsFile = staging.appending(path: "checksums.txt", directoryHint: .notDirectory)
        try await network.download(release.checksumURL(tag: tag), to: sumsFile) { _, _ in }
        let sums = (try? String(contentsOf: sumsFile, encoding: .utf8)) ?? ""
        guard let expected = release.expectedChecksum(in: sums) else {
            ParolaLog.error(.youtube, "\(tool) publishes no checksum for its download")
            throw LinkToolsFailure.checksumMismatch(tool)
        }

        let downloaded = staging.appending(path: release.asset, directoryHint: .notDirectory)
        try await network.download(release.assetURL(tag: tag), to: downloaded) { written, total in
            progress(LinkToolsProgress(tool: tool, bytesDone: written, bytesTotal: total, step: step, steps: steps))
        }
        try Task.checkCancellation()
        let downloadedBytes = (try? FileManager.default.attributesOfItem(atPath: downloaded.path)[.size] as? Int64) ?? 0
        progress(LinkToolsProgress(
            tool: tool, bytesDone: downloadedBytes, bytesTotal: downloadedBytes, step: step, steps: steps, phase: .checking
        ))
        guard try Self.sha256(of: downloaded) == expected else {
            ParolaLog.fault(.youtube, "\(tool) failed its checksum, so the download was deleted")
            throw LinkToolsFailure.checksumMismatch(tool)
        }

        let staged = staging.appending(path: tool.unitName, directoryHint: tool.isFolder ? .isDirectory : .notDirectory)
        if tool.isFolder {
            try await unpackFolder(downloaded, to: staged, tool: tool)
        } else {
            try await unpackDeno(downloaded, in: staging, to: staged)
        }
        let program = tool.isFolder ? staged.appending(path: tool.executableName, directoryHint: .notDirectory) : staged
        try Self.makeRunnable(program)
        guard try await runs(tool, at: program) else {
            ParolaLog.error(.youtube, "\(tool) downloaded but does not start")
            throw LinkToolsFailure.doesNotRun(tool)
        }

        let installedHash = try Self.sha256(of: program)
        let size = (try? FileManager.default.attributesOfItem(atPath: program.path)[.size] as? Int64) ?? 0
        let swap = try Swap.begin(replacing: folder.unit(for: tool), with: staged, aside: staging.appending(path: "replaced"))
        var manifest = folder.manifest()
        manifest[tool] = LinkToolsManifest.Entry(
            tag: tag, asset: release.asset, sha256: installedHash, size: size, installedAt: now()
        )
        manifest.lastCheck = now()
        do {
            try folder.write(manifest)
        } catch {
            swap.undo()
            throw LinkToolsFailure.cannotSave(detail: error.localizedDescription)
        }
        swap.commit()
        ParolaLog.notice(.youtube, "installed \(tool)")
    }

    /// Unpacks yt-dlp's archive into `folder` and keeps it only if it holds nothing but regular files and folders.
    private func unpackFolder(_ archive: URL, to folder: URL, tool: LinkTool) async throws {
        guard ArchiveGuard.isSafe(archive) else {
            ParolaLog.fault(.youtube, "the \(tool) archive holds more than files and folders inside its own folder, so it was refused")
            throw LinkToolsFailure.doesNotRun(tool)
        }
        let result = try await ToolProcess.run(
            "/usr/bin/ditto", ["-x", "-k", archive.path, folder.path], budget: .seconds(120), clock: clock
        )
        var info = stat()
        let program = folder.appending(path: tool.executableName, directoryHint: .notDirectory)
        guard result.ending == .exited(0), ArchiveGuard.holdsOnlyFilesAndFolders(in: folder),
              lstat(program.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG
        else {
            ParolaLog.error(.youtube, "the \(tool) archive did not unpack to a folder with its program in it")
            throw LinkToolsFailure.doesNotRun(tool)
        }
    }

    /// Takes the one regular file named `deno` from the top of the archive and ignores everything else it holds.
    private func unpackDeno(_ archive: URL, in staging: URL, to staged: URL) async throws {
        let unpacked = staging.appending(path: "unpacked", directoryHint: .isDirectory)
        let result = try await ToolProcess.run(
            "/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path], budget: .seconds(120), clock: clock
        )
        let candidate = unpacked.appending(path: "deno", directoryHint: .notDirectory)
        var info = stat()
        guard result.ending == .exited(0), lstat(candidate.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            ParolaLog.error(.youtube, "the Deno archive holds no regular file named deno")
            throw LinkToolsFailure.doesNotRun(.deno)
        }
        try Self.move(candidate, to: staged)
    }

    /// A tool's new copy put in place of its old one, which waits aside until the swap is final.
    private struct Swap {
        let staged: URL
        let target: URL
        let aside: URL
        let hadOld: Bool

        static func begin(replacing target: URL, with staged: URL, aside: URL) throws -> Swap {
            var info = stat()
            let hadOld = lstat(target.path, &info) == 0
            if hadOld, rename(target.path, aside.path) != 0 {
                throw LinkToolsFailure.cannotSave(detail: String(cString: strerror(errno)))
            }
            guard rename(staged.path, target.path) == 0 else {
                let detail = String(cString: strerror(errno))
                if hadOld { rename(aside.path, target.path) }
                throw LinkToolsFailure.cannotSave(detail: detail)
            }
            return Swap(staged: staged, target: target, aside: aside, hadOld: hadOld)
        }

        func undo() {
            if hadOld {
                rename(target.path, staged.path)
                rename(aside.path, target.path)
            } else {
                try? FileManager.default.removeItem(at: target)
            }
        }

        func commit() {
            if hadOld { try? FileManager.default.removeItem(at: aside) }
        }
    }

    private static func move(_ source: URL, to destination: URL) throws {
        do {
            try FileManager.default.moveItem(at: source, to: destination)
        } catch {
            throw LinkToolsFailure.cannotSave(detail: error.localizedDescription)
        }
    }

    /// Only a file whose checksum matched gets here.
    private static func makeRunnable(_ file: URL) throws {
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        } catch {
            throw LinkToolsFailure.cannotSave(detail: error.localizedDescription)
        }
        removexattr(file.path, "com.apple.quarantine", XATTR_NOFOLLOW)
    }

    private static func sha256(of file: URL) throws -> String {
        do {
            return try HuggingFaceDownloader.sha256Hex(of: file)
        } catch let error as CancellationError {
            throw error
        } catch {
            throw LinkToolsFailure.cannotSave(detail: error.localizedDescription)
        }
    }

    // MARK: - Checks

    /// Recorded in `tools.json`, still the file that was recorded, and it starts.
    private func isIntact(_ tool: LinkTool) async throws -> Bool {
        guard let entry = folder.manifest()[tool], entry.asset == tool.release.asset else { return false }
        let file = folder.file(for: tool)
        guard FileManager.default.isExecutableFile(atPath: file.path),
              (try? HuggingFaceDownloader.sha256Hex(of: file)) == entry.sha256
        else { return false }
        return try await runs(tool, at: file)
    }

    private func runs(_ tool: LinkTool, at file: URL) async throws -> Bool {
        let result = try await ToolProcess.run(
            file.path, ["--version"], budget: probeBudget, clock: clock, capturesFirstLine: true
        )
        guard case .exited(0) = result.ending, let line = result.firstLine else { return false }
        switch tool {
        case .ytDlp: return YtDlpVersion(line) != nil
        case .deno: return line.hasPrefix("deno ")
        }
    }

    private func findUpdates() async throws -> Updates {
        let manifest = folder.manifest()
        var updates = Updates()
        for tool in LinkTool.allCases {
            let latest = try await latestTag(of: tool)
            // A copy of another build (the single file yt-dlp used to ship as) is replaced whatever its tag.
            if let installed = manifest[tool],
               installed.asset != tool.release.asset || Self.isWorthInstalling(latest, over: installed.tag, for: tool) {
                updates[tool] = latest
            }
        }
        return updates
    }

    private func latestTag(of tool: LinkTool) async throws -> String {
        let tag = try await network.latestTag(of: tool.release.repository)
        guard LinkToolRelease.isPlausible(tag: tag) else { throw LinkToolsFailure.refused(httpStatus: nil) }
        return tag
    }

    private func recordCheck() {
        var manifest = folder.manifest()
        manifest.lastCheck = now()
        try? folder.write(manifest)
    }

    /// yt-dlp is worth updating whenever its release differs. Deno's patch releases come every week or two and yt-dlp
    /// needs none of them, so only a newer major or minor counts.
    static func isWorthInstalling(_ latest: String, over installed: String, for tool: LinkTool) -> Bool {
        guard latest != installed else { return false }
        guard tool == .deno, let new = majorMinor(of: latest), let old = majorMinor(of: installed) else { return true }
        return old.lexicographicallyPrecedes(new)
    }

    private static func majorMinor(of tag: String) -> [Int]? {
        let numbers = tag.drop { $0 == "v" }.split(separator: ".").prefix(2).compactMap { Int($0) }
        return numbers.count == 2 ? numbers : nil
    }
}
#endif
