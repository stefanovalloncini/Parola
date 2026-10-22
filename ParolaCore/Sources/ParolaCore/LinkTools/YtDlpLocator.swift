#if os(macOS)
import Foundation
import os

/// A yt-dlp the locator found, with what it needs to run.
public struct YtDlpTool: Sendable, Equatable {
    public enum Origin: Sendable, Equatable {
        case system
        case parola
    }

    public var path: String
    public var origin: Origin
    /// What `--version` printed when the locator probed this copy.
    public var version: YtDlpVersion?
    var folder: LinkToolsFolder
    var hidesSystemTools: Bool

    public init(
        path: String,
        origin: Origin = .system,
        version: YtDlpVersion? = nil,
        folder: LinkToolsFolder = .standard,
        hidesSystemTools: Bool = false
    ) {
        self.path = path
        self.origin = origin
        self.version = version
        self.folder = folder
        self.hidesSystemTools = hidesSystemTools
    }

    /// Parola's copy is told where its Deno and its cache are. A copy the user installed finds its own.
    public var arguments: [String] {
        guard origin == .parola else { return [] }
        return ["--js-runtimes", "deno:\(folder.file(for: .deno).path)", "--cache-dir", folder.ytDlpCache.path]
    }

    public var environment: [String: String] {
        var environment = YouTubeProcess.augmentedEnvironment(hidingSystemTools: hidesSystemTools)
        if origin == .parola {
            environment["DENO_DIR"] = folder.denoCache.path
            environment["DENO_NO_UPDATE_CHECK"] = "1"
        }
        return environment
    }

    /// Where a child of this tool looks for ffmpeg.
    var searchPath: String { environment["PATH"] ?? "" }
}

/// Where yt-dlp is: the one lookup the downloads, the CLI and Settings share.
///
/// The user's own copy (Homebrew's, or on `$PATH`) comes first while it runs, then Parola's.
public struct YtDlpLocator: Sendable {
    public var folder: LinkToolsFolder
    /// Where the user's own yt-dlp may be. Nil looks in Homebrew's folders and on `$PATH`.
    public var systemDirectories: [String]?

    public static let standard = YtDlpLocator()

    public init(folder: LinkToolsFolder = .standard, systemDirectories: [String]? = nil) {
        self.folder = folder
        self.systemDirectories = systemDirectories
    }

    /// A Mac without Homebrew, for a sandbox: only Parola's copy, and what it starts sees no Homebrew either.
    public static func parolaOnly(folder: LinkToolsFolder = .standard) -> YtDlpLocator {
        YtDlpLocator(folder: folder, systemDirectories: [])
    }

    private var hidesSystemTools: Bool { systemDirectories?.isEmpty == true }

    /// The `PATH` yt-dlp and ffmpeg run with: Homebrew's folders are on it unless a sandbox hides them.
    var childSearchPath: String {
        YouTubeProcess.augmentedEnvironment(hidingSystemTools: hidesSystemTools)["PATH"] ?? ""
    }

    /// The first copy on disk that isn't known to be broken, taken on trust: for the first paint of a view.
    public func locate() -> YtDlpTool? {
        for path in candidates() {
            let known = Self.probed(path)
            if known != Probed.broken { return tool(at: path, version: known?.version) }
        }
        return nil
    }

    /// The first copy whose `--version` runs. Each copy is probed once per process.
    public func locateWorking() async -> YtDlpTool? {
        for path in candidates() {
            if let version = await probe(path) { return tool(at: path, version: version) }
        }
        return nil
    }

    private func tool(at path: String, version: YtDlpVersion?) -> YtDlpTool {
        YtDlpTool(
            path: path,
            origin: folder.contains(path: path) ? .parola : .system,
            version: version,
            folder: folder,
            hidesSystemTools: hidesSystemTools
        )
    }

    private func candidates() -> [String] {
        var directories = systemDirectories ?? Self.defaultDirectories
        directories = directories.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
        let paths = directories.map { "\($0)/yt-dlp" } + [folder.file(for: .ytDlp).path]
        var seen = Set<String>()
        let isComplete = folder.isComplete()
        return paths.filter { path in
            guard FileManager.default.isExecutableFile(atPath: path), seen.insert(path).inserted else { return false }
            return !folder.contains(path: path) || isComplete
        }
    }

    private static var defaultDirectories: [String] {
        let onPath = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] + onPath
    }

    // MARK: - Probe

    private struct ProbeKey: Hashable {
        var path: String
        var size: Int64
        var modified: Date
    }

    private enum Probed: Sendable, Equatable {
        case works(YtDlpVersion)
        case broken

        var version: YtDlpVersion? {
            if case .works(let version) = self { version } else { nil }
        }
    }

    private static let results = OSAllocatedUnfairLock(initialState: [ProbeKey: Probed]())

    /// A copy is the same copy until its path, size or date changes, whatever symlink it was found through.
    private static func key(for path: String) -> ProbeKey? {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: resolved),
              let size = attributes[.size] as? Int64, let modified = attributes[.modificationDate] as? Date
        else { return nil }
        return ProbeKey(path: resolved, size: size, modified: modified)
    }

    private static func probed(_ path: String) -> Probed? {
        guard let key = key(for: path) else { return nil }
        return results.withLock { $0[key] }
    }

    /// Parola's own copy is a PyInstaller build that takes about eight seconds to start on a busy Mac, so it gets the installer's allowance.
    /// A copy that is only slow is not remembered as broken.
    private static func probeBudget(for path: String, in folder: LinkToolsFolder) -> Duration {
        folder.contains(path: path) ? .seconds(30) : .seconds(10)
    }

    private func probe(_ path: String) async -> YtDlpVersion? {
        guard let key = Self.key(for: path) else { return nil }
        if let known = Self.results.withLock({ $0[key] }) { return known.version }
        let environment = YouTubeProcess.augmentedEnvironment(hidingSystemTools: hidesSystemTools)
        let result: ToolProcess.Result
        do {
            result = try await ToolProcess.run(
                path, ["--version"], environment: environment, budget: Self.probeBudget(for: path, in: folder),
                capturesFirstLine: true
            )
        } catch {
            return nil
        }
        let outcome: Probed
        if case .exited(0) = result.ending, let version = result.firstLine.flatMap({ YtDlpVersion($0) }) {
            outcome = .works(version)
        } else if case .timedOut = result.ending {
            ParolaLog.notice(.youtube, "a yt-dlp on this Mac was too slow to answer")
            return nil
        } else {
            outcome = .broken
            ParolaLog.notice(.youtube, "a yt-dlp on this Mac does not run, so it is skipped")
        }
        Self.results.withLock { $0[key] = outcome }
        return outcome.version
    }
}
#endif
