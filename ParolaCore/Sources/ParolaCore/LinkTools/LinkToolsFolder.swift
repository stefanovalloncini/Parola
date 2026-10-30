#if os(macOS)
import Foundation

/// What `tools.json` records about the tools Parola installed, written after their files.
public struct LinkToolsManifest: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var tag: String
        public var asset: String
        /// Of the installed file, which for Deno is the unpacked `deno` and not the zip.
        public var sha256: String
        public var size: Int64
        public var installedAt: Date

        public init(tag: String, asset: String, sha256: String, size: Int64, installedAt: Date) {
            self.tag = tag
            self.asset = asset
            self.sha256 = sha256
            self.size = size
            self.installedAt = installedAt
        }
    }

    public var tools: [String: Entry]
    public var lastCheck: Date?

    public init(tools: [String: Entry] = [:], lastCheck: Date? = nil) {
        self.tools = tools
        self.lastCheck = lastCheck
    }

    public subscript(tool: LinkTool) -> Entry? {
        get { tools[tool.rawValue] }
        set { tools[tool.rawValue] = newValue }
    }
}

/// A look at Parola's own copies, cheap enough for a view to ask for.
public struct LinkToolsStatus: Equatable, Sendable {
    public var ytDlpTag: String?
    public var denoTag: String?
    public var lastCheck: Date?
    /// Both tools are in `tools.json` and both files exist and run. Parola's copy counts only as a pair.
    public var isComplete: Bool
    /// What removing the tools frees: the two tools and what they cached.
    public var bytesOnDisk: Int64

    public var hasAnything: Bool { ytDlpTag != nil || denoTag != nil || bytesOnDisk > 0 }
}

/// Where Parola keeps its own yt-dlp and Deno: `~/Library/Application Support/Parola/Tools` for the app and the CLI alike.
public struct LinkToolsFolder: Sendable, Equatable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public static var standard: LinkToolsFolder {
        LinkToolsFolder(root: URL.applicationSupportDirectory.appending(path: "Parola/Tools", directoryHint: .isDirectory))
    }

    /// What an install swaps as one piece: Deno's file, or yt-dlp's folder.
    func unit(for tool: LinkTool) -> URL {
        root.appending(path: tool.unitName, directoryHint: tool.isFolder ? .isDirectory : .notDirectory)
    }

    /// The program that starts a tool.
    public func file(for tool: LinkTool) -> URL {
        tool.isFolder ? unit(for: tool).appending(path: tool.executableName, directoryHint: .notDirectory) : unit(for: tool)
    }

    /// The program that starts a tool as it is on disk now. A yt-dlp installed before it became a folder is one file.
    public func runnableFile(for tool: LinkTool) -> URL? {
        let candidates = tool.isFolder ? [file(for: tool), unit(for: tool)] : [file(for: tool)]
        return candidates.first { Self.isRunnableFile($0) }
    }

    private static func isRunnableFile(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG && access(url.path, X_OK) == 0
    }

    public var manifestFile: URL { root.appending(path: "tools.json", directoryHint: .notDirectory) }

    /// What yt-dlp caches (`--cache-dir`).
    public var ytDlpCache: URL { root.appending(path: "cache", directoryHint: .isDirectory) }

    /// What Deno caches and compiles (`DENO_DIR`).
    public var denoCache: URL { root.appending(path: "deno-cache", directoryHint: .isDirectory) }

    static let stagingPrefix = ".staging-"

    func makeStagingFolder() throws -> URL {
        let staging = root.appending(path: "\(Self.stagingPrefix)\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        return staging
    }

    func removeLeftoverStaging() {
        for folder in stagingFolders() { try? FileManager.default.removeItem(at: folder) }
    }

    private func stagingFolders() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { $0.hasPrefix(Self.stagingPrefix) }.map { root.appending(path: $0, directoryHint: .isDirectory) }
    }

    public func manifest() -> LinkToolsManifest {
        guard let data = try? Data(contentsOf: manifestFile) else { return LinkToolsManifest() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(LinkToolsManifest.self, from: data)) ?? LinkToolsManifest()
    }

    func write(_ manifest: LinkToolsManifest) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: manifestFile, options: .atomic)
    }

    public func status() -> LinkToolsStatus {
        let manifest = manifest()
        return LinkToolsStatus(
            ytDlpTag: manifest[.ytDlp]?.tag,
            denoTag: manifest[.deno]?.tag,
            lastCheck: manifest.lastCheck,
            isComplete: isComplete(manifest),
            bytesOnDisk: bytesOnDisk()
        )
    }

    /// Both tools are in `tools.json` and both programs exist and are executable.
    public func isComplete() -> Bool {
        isComplete(manifest())
    }

    private func isComplete(_ manifest: LinkToolsManifest) -> Bool {
        LinkTool.allCases.allSatisfy { tool in manifest[tool] != nil && runnableFile(for: tool) != nil }
    }

    /// Whether `path` is one of this folder's files once symlinks are followed, however the caller came by it.
    public func contains(path: String) -> Bool {
        let folder = root.resolvingSymlinksInPath().path
        let candidate = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return candidate.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    private func bytesOnDisk() -> Int64 {
        LinkTool.allCases.map(unit(for:)).reduce(0) { $0 + Self.bytes(under: $1) }
            + [ytDlpCache, denoCache].reduce(0) { $0 + Self.bytes(under: $1) }
    }

    private static func bytes(under url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
        func size(of item: URL) -> Int64 {
            let values = try? item.resourceValues(forKeys: keys)
            return values?.isRegularFile == true ? Int64(values?.fileSize ?? 0) : 0
        }
        var total = size(of: url)
        if let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) {
            for case let item as URL in walker { total += size(of: item) }
        }
        return total
    }

    /// Deletes the names Parola puts here, one by one: never a recursive delete of whatever the folder resolves to.
    func removeEverything() throws {
        let fm = FileManager.default
        let names = LinkTool.allCases.map(unit(for:)) + [manifestFile, ytDlpCache, denoCache] + stagingFolders()
        for url in names {
            do {
                try fm.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                continue
            } catch {
                throw LinkToolsFailure.cannotSave(detail: error.localizedDescription)
            }
        }
        rmdir(root.path)
    }
}
#endif
