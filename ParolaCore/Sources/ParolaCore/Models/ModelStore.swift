import Foundation
import os

/// The catalog and installed-model views of one filesystem scan.
public struct ModelScan: Sendable {
    public let catalog: [ModelInfo]
    public let installed: [ModelInfo]
    /// Every folder in Added Models, the ones that can't run included.
    public var addedFolders: [AddedModelFolder] = []
    /// The added folders that pass the check, as the pickers list them. `catalog` and `installed` hold them too.
    public var addedVariants: [ModelVariant] = []
    /// The catalog models with files on disk that can't run as they are, by id.
    public var incomplete: [String: IncompleteModel] = [:]
    /// The models folder can't be reached: the disk it is on isn't connected.
    public var folderIsAway = false

    /// `catalog` as every picker and listing shows it: a variant offered only once installed stays out until it is.
    public var listedCatalog: [ModelInfo] {
        catalog.filter { ModelCatalog.isListed($0.name, installed: $0.isInstalled) }
    }
}

/// A model whose files are partly here. Its download fetches only what is missing.
public struct IncompleteModel: Sendable, Hashable {
    public enum Reason: Sendable, Hashable {
        /// A download that stopped before its last file.
        case interrupted
        /// It was whole once, and a file has gone or is cut short.
        case damaged
        /// It is whole, but this release reads a newer version of it.
        case outdated
    }

    public let reason: Reason
    public let heldBytes: Int64
    /// This app is fetching it right now, whoever asked.
    public let isComing: Bool

    public init(reason: Reason, heldBytes: Int64, isComing: Bool = false) {
        self.reason = reason
        self.heldBytes = heldBytes
        self.isComing = isComing
    }
}

/// The slice of a Whisper `config.json` that identifies which checkpoint a folder holds.
private struct WhisperCheckpointConfig: Decodable {
    let decoderLayers: Int?

    enum CodingKeys: String, CodingKey {
        case decoderLayers = "decoder_layers"
    }
}

/// Weights an earlier release installed for a variant that has since moved to another folder.
/// Nothing loads them; `ModelStore.deleteLeftovers(variant:)` clears them.
public struct SupersededInstall: Sendable, Hashable {
    public let variantID: String
    public let displayName: String
    public let url: URL
}

/// Manages the on-disk cache of transcription models.
///
/// Both the macOS app and the CLI use the same cache directory so a model
/// downloaded by either is visible to the other.
///
/// Configuration is immutable after init and the scan cache sits behind a lock, so the type is
/// `Sendable` without actor isolation.
public final class ModelStore: Sendable {
    /// Set before the first `shared` access to point the singleton at another folder; the
    /// app writes it from `--models=` so a sandboxed launch never reads the real model store.
    public nonisolated(unsafe) static var sharedDirectoryOverride: URL?

    /// Set before the first `shared` access to replace the disk-space reading; the app writes it from `--test-free-space=`.
    public nonisolated(unsafe) static var sharedFreeSpaceOverride: Int64?

    public static let shared = ModelStore(
        modelsDirectory: sharedDirectoryOverride,
        diskSpace: sharedFreeSpaceOverride.map { DiskSpace.fixed($0) } ?? DiskSpace.reading,
        publishesAddedModels: true
    )

    /// A download needs this much beyond the model's own size, so the next recording is not cut short.
    public static let spareDiskBytes: Int64 = 1_000_000_000

    private let modelsDirectory: URL
    private let readDiskSpace: @Sendable (URL) -> DiskSpace?
    private let managedConfiguration: ManagedConfiguration
    let downloadGate = DownloadGate()
    private let cachedScanState = OSAllocatedUnfairLock<CachedScan?>(initialState: nil)
    private let publishesAddedModels: Bool
    let moveToTrash: @Sendable (URL) throws -> Void

    public static let storageOverrideKey = "parola.modelsStoragePath"

    private static let orphanScanRootRelativePaths = [
        "models/argmaxinc/whisperkit-coreml",
        "models/FluidInference",
        "models/openai",
    ]

    /// Tokenizer/config assets WhisperKit caches alongside a model. A directory holding only
    /// these (e.g. an `openai/whisper-tiny` tokenizer dir) is not a runnable model.
    static let modelMetadataFilenames: Set<String> = [
        "config.json", "tokenizer.json", "tokenizer_config.json",
        "generation_config.json", "preprocessor_config.json",
        "special_tokens_map.json", "vocab.json", "merges.txt",
        "added_tokens.json", "normalizer.json", "readme.md",
    ]

    private var orphanScanRoots: [URL] {
        Self.orphanScanRootRelativePaths.map {
            modelsDirectory.appendingPathComponent($0, isDirectory: true)
        }
    }

    /// Directories the app fills for a background service rather than for a catalog model. They live
    /// under the same scan roots but are in use, so the orphan list must not offer them for deletion.
    private var serviceOwnedDirectories: [URL] { speakerModelDirectories }

    public init(
        modelsDirectory: URL? = nil,
        defaults: UserDefaults = .standard,
        sharedOverrideFile: URL = ModelStore.sharedOverrideFileURL,
        managedConfiguration: ManagedConfiguration = .shared,
        diskSpace: @escaping @Sendable (URL) -> DiskSpace? = DiskSpace.reading,
        publishesAddedModels: Bool = false,
        moveToTrash: @escaping @Sendable (URL) throws -> Void = { try Trash.move($0) }
    ) {
        self.managedConfiguration = managedConfiguration
        self.readDiskSpace = diskSpace
        self.publishesAddedModels = publishesAddedModels
        self.moveToTrash = moveToTrash
        self.modelsDirectory = modelsDirectory
            ?? Self.configuredDirectory(defaults: defaults, sharedOverrideFile: sharedOverrideFile)
        do {
            try FileManager.default.createDirectory(
                at: self.modelsDirectory,
                withIntermediateDirectories: true
            )
        } catch {
            ParolaLog.error(.models, "could not create the models directory", [.error: .error(error)])
        }
    }

    /// Cross-process home of the storage override. The app writes it whenever the setting
    /// changes, so the `parola` CLI — a separate defaults domain — resolves the same folder.
    public static var sharedOverrideFileURL: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent(AppVariant.current.name, isDirectory: true)
            .appendingPathComponent("models-path.txt", isDirectory: false)
    }

    /// Writes the storage override to the shared file, or removes the file for nil/blank.
    public static func writeSharedOverride(_ path: String?, to file: URL = sharedOverrideFileURL) {
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? trimmed.write(to: file, atomically: true, encoding: .utf8)
    }

    private static func sharedOverridePath(at file: URL) -> String? {
        guard let raw = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The folder a store made without an explicit directory uses: the defaults override, then the shared file, then the default.
    public static func configuredDirectory(
        defaults: UserDefaults = .standard,
        sharedOverrideFile: URL = sharedOverrideFileURL
    ) -> URL {
        if let raw = defaults.string(forKey: storageOverrideKey), !raw.trimmingCharacters(in: .whitespaces).isEmpty {
            return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true)
        }
        if let shared = sharedOverridePath(at: sharedOverrideFile) {
            return URL(fileURLWithPath: (shared as NSString).expandingTildeInPath, isDirectory: true)
        }
        return defaultDirectory
    }

    public static var defaultDirectory: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent(AppVariant.current.name, isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    public var directory: URL { modelsDirectory }

    /// Whether the models folder is out of reach. One that can be made again was deleted, and is; the rest are on a disk that is away.
    public var folderIsAway: Bool {
        !FileManager.default.fileExists(atPath: modelsDirectory.path)
            && (try? FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)) == nil
    }

    /// Free room on the models folder's volume. It counts purgeable space, which takes tens of milliseconds, so keep it off the main thread.
    public func diskSpace() -> DiskSpace? {
        readDiskSpace(modelsDirectory)
    }

    /// Returns the on-disk path for a model variant: the catalog's repo + subpath, an added model's folder, or the
    /// legacy WhisperKit path for any other name.
    public func installedURL(for variant: String) -> URL {
        if let entry = ModelCatalog.shippedVariant(id: variant) {
            return installedURL(for: entry.downloadSource)
        }
        if let added = addedModelURL(named: variant) { return added }
        return installedURL(for: ModelDownloadSource(
            huggingFaceRepo: "argmaxinc/whisperkit-coreml",
            subpath: variant
        ))
    }

    public func installedURL(for source: ModelDownloadSource) -> URL {
        modelsDirectory
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent(source.installDirectory, isDirectory: true)
    }

    /// Folders an earlier release installed a variant into, existing or not, minus any overlapping a live one.
    private func supersededURLs(
        for source: ModelDownloadSource,
        among catalog: [ModelVariant] = ModelCatalog.all
    ) -> [URL] {
        let liveURLs = catalog.map { installedURL(for: $0.downloadSource) }
            + [installedURL(for: source)]
            + serviceOwnedDirectories
        let livePaths = liveURLs.map(Self.comparablePath)
        return source.supersededInstallDirectories
            .map {
                modelsDirectory
                    .appendingPathComponent("models", isDirectory: true)
                    .appendingPathComponent($0, isDirectory: true)
            }
            .filter { url in
                let path = Self.comparablePath(url)
                return !livePaths.contains { Self.overlap($0, path) }
            }
    }

    private static func overlap(_ a: String, _ b: String) -> Bool {
        a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/")
    }

    /// Lowercased because the default APFS volume ignores case, so two spellings can name one folder.
    private static func comparablePath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
    }

    /// Leftover weights from a variant that has since moved to another folder, so a caller can
    /// show what an upgrade orphaned. Only directories that still hold weights are listed.
    public func supersededInstalls() -> [SupersededInstall] {
        supersededInstalls(among: ModelCatalog.all)
    }

    func supersededInstalls(among catalog: [ModelVariant]) -> [SupersededInstall] {
        catalog.flatMap { variant in
            supersededURLs(for: variant.downloadSource, among: catalog)
                .filter { url in
                    guard let entries = try? FileManager.default.contentsOfDirectory(
                        at: url, includingPropertiesForKeys: [.isDirectoryKey]
                    ) else { return false }
                    return containsModelWeights(in: entries)
                }
                .map {
                    SupersededInstall(variantID: variant.id, displayName: variant.displayName, url: $0)
                }
        }
    }

    /// Returns the curated catalog merged with what's actually on disk.
    /// Filters by the managed-config engine allowlist if one is set.
    public func catalog() -> [ModelInfo] {
        scan().catalog
    }

    /// `catalog()` as the pickers and listings show it.
    public func listedCatalog() -> [ModelInfo] {
        scan().listedCatalog
    }

    /// Returns models present on disk, even if not in the curated catalog. Includes
    /// orphan directories left by older app versions or by engine wrappers that
    /// used a different naming convention.
    public func installedModels() throws -> [ModelInfo] {
        scan().installed
    }

    /// One scan root's immediate subdirectories, plus the entry names and modification dates that
    /// tell a repeat scan whether anything under it moved.
    private struct RootListing: Sendable {
        let root: URL
        let directories: [URL]
        let stamp: [String: Date]
    }

    private struct ScanRoots: Sendable {
        let listings: [RootListing]
        let allowedVariants: [ModelVariant]
        let folderIsAway: Bool
    }

    private struct CachedScan: Sendable {
        let stamps: [[String: Date]]
        let allowedVariants: [ModelVariant]
        let scan: ModelScan

        func matches(_ roots: ScanRoots) -> Bool {
            allowedVariants == roots.allowedVariants && stamps == roots.listings.map(\.stamp) && scan.folderIsAway == roots.folderIsAway
        }
    }

    /// Reads the model directories once and derives both the catalog and installed-model views.
    /// A repeat call whose scan roots are unchanged replays the previous result.
    ///
    /// The stamp covers each root's entries and their modification dates, so an install, a delete
    /// or a finished download is picked up. A mutation buried deeper — weights appearing inside an
    /// existing `.mlmodelc` — is not; that model still reports installed until something at the top
    /// of its directory changes, and a wrong claim surfaces when the engine fails to load it.
    public func scan() -> ModelScan {
        let roots = scanRoots()
        if let cached = cachedScanState.withLock({ $0 }), cached.matches(roots) {
            return upToDate(cached.scan)
        }
        let scan = performScan(roots)
        if publishesAddedModels { ModelCatalog.publishAdded(scan.addedVariants) }
        cachedScanState.withLock {
            $0 = CachedScan(
                stamps: roots.listings.map(\.stamp),
                allowedVariants: roots.allowedVariants,
                scan: scan
            )
        }
        return scan
    }

    /// The last scan, or nil once the scan roots stop looking the way they did when it ran.
    /// Revalidating re-lists each root, so this is real I/O — a fraction of a millisecond on a local
    /// disk, unbounded on a network volume — but it skips the per-model walk a full scan does.
    public func cachedScan() -> ModelScan? {
        guard let cached = cachedScanState.withLock({ $0 }) else { return nil }
        return cached.matches(scanRoots()) ? upToDate(cached.scan) : nil
    }

    /// A part grows, and a download begins and ends, without a trace in the stamps.
    private func upToDate(_ scan: ModelScan) -> ModelScan {
        var scan = scan
        for (id, model) in scan.incomplete { scan.incomplete[id] = incompleteModel(id, model.reason) }
        return scan
    }

    private func incompleteModel(_ id: String, _ reason: IncompleteModel.Reason) -> IncompleteModel {
        incompleteModel(id, reason, at: installedURL(for: id))
    }

    private func incompleteModel(_ id: String, _ reason: IncompleteModel.Reason, at folder: URL) -> IncompleteModel {
        IncompleteModel(reason: reason, heldBytes: Int64(directorySize(folder) ?? 0), isComing: downloadGate.isBusy(with: id))
    }

    /// For a download that has a folder of its own and no row in the catalog.
    func incomplete(at folder: URL, id: String) -> IncompleteModel? {
        HuggingFaceDownloader.incompleteReason(at: folder).map { incompleteModel(id, $0, at: folder) }
    }

    private func scanRoots() -> ScanRoots {
        var seenPaths: Set<String> = []
        var roots: [URL] = []
        let candidates = orphanScanRoots + [addedModelsDirectory] + ModelCatalog.all.map {
            installedURL(for: $0.downloadSource).deletingLastPathComponent()
        }
        for candidate in candidates where seenPaths.insert(candidate.standardizedFileURL.path).inserted {
            roots.append(candidate)
        }

        let keys: [URLResourceKey] = [.contentModificationDateKey, .isDirectoryKey]
        let listings = roots.map { root -> RootListing in
            let entries = (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: keys
            )) ?? []
            var stamp: [String: Date] = [:]
            var directories: [URL] = []
            for entry in entries {
                let values = try? entry.resourceValues(forKeys: Set(keys))
                stamp[entry.lastPathComponent] = values?.contentModificationDate ?? .distantPast
                if values?.isDirectory == true, !entry.lastPathComponent.hasPrefix(".") {
                    directories.append(entry)
                }
            }
            return RootListing(root: root, directories: directories, stamp: stamp)
        }
        return ScanRoots(
            listings: listings,
            allowedVariants: managedConfiguration.filterAllowed(ModelCatalog.all),
            folderIsAway: folderIsAway
        )
    }

    private func performScan(_ roots: ScanRoots) -> ModelScan {
        var catalogEntries: [ModelInfo] = []
        var installedByID: [String: ModelInfo] = [:]
        var incomplete: [String: IncompleteModel] = [:]

        for variant in roots.allowedVariants {
            let url = installedURL(for: variant.downloadSource)
            let onDisk = isFullyDownloaded(at: url, expecting: variant)
            // Apple Speech ships with macOS: the catalog always calls it installed, and it owns no
            // directory, so the installed-models view only lists it if one somehow exists.
            let builtIn = variant.engineID == .appleSpeech
            catalogEntries.append(modelInfo(
                for: variant,
                url: builtIn ? nil : (onDisk ? url : nil),
                isInstalled: builtIn || onDisk
            ))
            if onDisk {
                installedByID[variant.id] = modelInfo(for: variant, url: url, isInstalled: true)
            } else if !builtIn, let reason = incompleteReason(at: url, for: variant) {
                incomplete[variant.id] = incompleteModel(variant.id, reason)
            }
        }

        // Superseded directories are reserved too: listing one as an orphan would show a second
        // row under the variant's own id, claiming installed for a model nothing can load.
        let catalogDirectories = ModelCatalog.all.flatMap {
            [installedURL(for: $0.downloadSource)] + supersededURLs(for: $0.downloadSource)
        }
        let reservedPaths: Set<String> = Set(
            (catalogDirectories + serviceOwnedDirectories).map(\.standardizedFileURL.path)
        )
        let orphanRootPaths = Set(orphanScanRoots.map(\.standardizedFileURL.path))

        for listing in roots.listings where orphanRootPaths.contains(listing.root.standardizedFileURL.path) {
            for url in listing.directories {
                if reservedPaths.contains(url.standardizedFileURL.path) { continue }
                let id = url.lastPathComponent
                if installedByID[id] != nil { continue }
                guard let entries = try? FileManager.default.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: [.isDirectoryKey]
                ), containsModelWeights(in: entries) else { continue }
                installedByID[id] = ModelInfo(
                    name: id,
                    label: id,
                    approximateSizeBytes: nil,
                    isMultilingual: !id.hasSuffix(".en"),
                    isInstalled: true,
                    installedURL: url
                )
            }
        }

        let addedRoot = addedModelsDirectory.standardizedFileURL.path
        let addedDirectories = roots.listings.first { $0.root.standardizedFileURL.path == addedRoot }?.directories ?? []
        var addedFolders: [AddedModelFolder] = []
        var addedVariants: [ModelVariant] = []
        for url in addedDirectories.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = url.lastPathComponent
            let problem = ModelCatalog.all.contains { $0.id.lowercased() == name.lowercased() }
                ? .catalogName(name)
                : AddedModelCheck.problem(at: url, tokenizerCache: tokenizerCacheDirectory)
            addedFolders.append(AddedModelFolder(name: name, url: url, problem: problem))
            guard problem == nil else { continue }
            let variant = ModelVariant.added(named: name, at: url, sizeBytes: Int64(directorySize(url) ?? 0))
            guard !managedConfiguration.filterAllowed([variant]).isEmpty else { continue }
            let info = modelInfo(for: variant, url: url, isInstalled: true)
            addedVariants.append(variant)
            catalogEntries.append(info)
            installedByID[name] = info
        }

        return ModelScan(
            catalog: catalogEntries,
            installed: installedByID.values.sorted { $0.name < $1.name },
            addedFolders: addedFolders,
            addedVariants: addedVariants,
            incomplete: incomplete,
            folderIsAway: roots.folderIsAway
        )
    }

    /// Why a folder that isn't a whole install holds model files; nil when it holds none, or another checkpoint's.
    private func incompleteReason(at url: URL, for variant: ModelVariant) -> IncompleteModel.Reason? {
        let entries = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        if let sidecar = try? DownloadSidecar.read(at: url.appendingPathComponent(HuggingFaceDownloader.sidecarFilename)) {
            if sidecar.repairs == true { return .damaged }
            return containsModelWeights(in: entries) || HuggingFaceDownloader.holdsParts(at: url) ? .interrupted : nil
        }
        if let pin = variant.downloadSource.pin, let revision = HuggingFaceDownloader.installedRevision(at: url), revision != pin.revision {
            return .outdated
        }
        guard containsModelWeights(in: entries) else { return nil }
        let whole = compiledBundlesAreComplete(in: entries) && HuggingFaceDownloader.holdsEveryFile(at: url)
        return whole && variant.downloadSource.pin == nil ? nil : .damaged
    }

    /// A model directory counts as installed only when no download sidecar remains and the
    /// directory actually holds weights. HuggingFaceDownloader leaves that sidecar behind while a
    /// fetch is incomplete and removes it on success; the weights check catches the directories an
    /// engine downloader creates but fills somewhere else.
    private func isFullyDownloaded(at url: URL, expecting variant: ModelVariant? = nil) -> Bool {
        if let pin = variant?.downloadSource.pin { return holdsPinnedFiles(pin, at: url) }
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey]
        ) else { return false }
        guard !entries.contains(where: { $0.lastPathComponent == HuggingFaceDownloader.sidecarFilename })
        else { return false }
        return containsModelWeights(in: entries)
            && compiledBundlesAreComplete(in: entries)
            && checkpointMatches(variant, at: url)
            && HuggingFaceDownloader.holdsEveryFile(at: url)
    }

    /// A finished download of the pinned commit, every file it names still there. Another commit's files read as not installed.
    private func holdsPinnedFiles(_ pin: ModelDownloadPin, at url: URL) -> Bool {
        guard HuggingFaceDownloader.installedRevision(at: url) == pin.revision,
              HuggingFaceDownloader.holdsEveryFile(at: url) else { return false }
        return pin.include.allSatisfy { entry in
            guard entry.hasSuffix("/") else { return FileManager.default.fileExists(atPath: url.appendingPathComponent(entry).path) }
            let folder = url.appendingPathComponent(String(entry.dropLast()), isDirectory: true)
            guard folder.pathExtension == "mlmodelc" else {
                return (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == false
            }
            return AddedModelCheck.compiledBundleIsComplete(folder)
        }
    }

    /// Guards against the wrong checkpoint sitting under the right folder name — weights left by an
    /// older catalog, or a repo folder whose contents don't match what its name advertises. A config
    /// we can't read or that omits the depth passes: a re-download is worse than a missed check.
    private func checkpointMatches(_ variant: ModelVariant?, at url: URL) -> Bool {
        guard let expected = variant?.expectedDecoderLayers else { return true }
        guard let data = try? Data(contentsOf: url.appendingPathComponent("config.json")),
              let config = try? JSONDecoder().decode(WhisperCheckpointConfig.self, from: data),
              let layers = config.decoderLayers
        else { return true }
        return layers == expected
    }

    private func compiledBundlesAreComplete(in entries: [URL]) -> Bool {
        entries.allSatisfy { bundle in
            // A compiled bundle is a directory; anything else with that extension isn't one.
            guard bundle.pathExtension == "mlmodelc",
                  (try? bundle.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            else { return true }
            return AddedModelCheck.compiledBundleIsComplete(bundle)
        }
    }

    /// True when a directory holds something other than tokenizer/config metadata —
    /// i.e. it actually carries model weights. Hidden entries (`.cache`) are ignored.
    private func containsModelWeights(in entries: [URL]) -> Bool {
        entries.contains { entry in
            let name = entry.lastPathComponent
            guard !name.hasPrefix(".") else { return false }
            return !Self.modelMetadataFilenames.contains(name.lowercased())
        }
    }

    /// Deletes a model directory regardless of whether it's in the curated catalog.
    /// For orphan directories (id not in the catalog), removes the on-disk folder by walking
    /// the known repo roots — useful for cleaning up stale paths left by older releases.
    public func deleteAny(idOrPath name: String) throws {
        if ModelCatalog.shippedVariant(id: name) != nil || addedModelURL(named: name) != nil {
            try delete(variant: name)
            return
        }
        guard !name.contains("/"), name != ".", name != ".." else {
            throw ParolaError.modelNotFound(name)
        }
        let reservedPaths = Set(serviceOwnedDirectories.map(\.standardizedFileURL.path))
        for root in orphanScanRoots {
            let candidate = root.appendingPathComponent(name, isDirectory: true)
            guard !reservedPaths.contains(candidate.standardizedFileURL.path) else { continue }
            if FileManager.default.fileExists(atPath: candidate.path) {
                do {
                    try FileManager.default.removeItem(at: candidate)
                    return
                } catch {
                    ParolaLog.error(
                        .models,
                        "delete failed for \(ModelToken(name))",
                        [.error: .error(error)]
                    )
                    throw ParolaError.ioError("Failed to delete \(name): \(error.localizedDescription)")
                }
            }
        }
        throw ParolaError.modelNotFound(name)
    }

    private func modelInfo(for variant: ModelVariant, url: URL?, isInstalled: Bool) -> ModelInfo {
        ModelInfo(
            name: variant.id,
            label: variant.displayName,
            approximateSizeBytes: Int(variant.sizeBytes),
            isMultilingual: variant.languageScope.map { !$0.isEnglishOnly } ?? true,
            isInstalled: isInstalled,
            installedURL: url
        )
    }

    public func isInstalled(_ variant: String) -> Bool {
        let entry = ModelCatalog.shippedVariant(id: variant)
        if entry?.engineID == .appleSpeech { return true }
        if entry == nil, let added = addedModelURL(named: variant) {
            return AddedModelCheck.problem(at: added, tokenizerCache: tokenizerCacheDirectory) == nil
        }
        return isFullyDownloaded(at: installedURL(for: variant), expecting: entry)
    }

    /// Downloads a model variant into our cache directory. If already present, returns immediately.
    /// Concurrent calls for the same variant are serialized; the loser returns the winner's result.
    /// - Parameter progress: 0.0–1.0, called once per whole percent and never lower than the call before.
    /// - Parameter urlSession: Only reaches the HuggingFace path; a registry engine's own downloader ignores it.
    public func download(
        variant: String,
        progress: (@Sendable (Double) -> Void)? = nil,
        registry: EngineRegistry = .shared,
        urlSession: URLSession = .shared
    ) async throws -> URL {
        let progress = progress.map(DownloadProgressGate.gating)
        if isInstalled(variant) {
            progress?(1.0)
            return installedURL(for: variant)
        }
        if let problem = addedModelProblem(variant) { throw problem }
        try checkDownloadPolicy(variant: variant)
        if ModelCatalog.shippedVariant(id: variant) == nil,
           let suggestion = ModelCatalog.closestMatch(for: variant) {
            ParolaLog.error(.models, "unknown model \(ModelToken(variant))")
            throw ParolaError.unknownModel(variant, suggestion: suggestion.id)
        }
        try checkFolderIsHere(for: variant)
        try checkRoomForDownload(variant: variant)
        let awake = KeepAwake.system.hold("Downloading a model")
        defer { awake.end() }
        return try await downloadGate.serialized(variant) {
            ParolaLog.info(
                .models,
                "download starting for \(ModelToken(variant))",
                Self.catalogSizeFields(variant)
            )
            return try await self.downloadNow(
                variant: variant,
                progress: progress,
                registry: registry,
                urlSession: urlSession
            )
        }
    }

    /// Checks an installed model against the checksums its download left. False when a file fails, or there are none to go by: the model
    /// then reads as not installed, and its next download fetches only what differs.
    public func recheck(variant: String) throws -> Bool {
        guard let source = ModelCatalog.shippedVariant(id: variant)?.downloadSource else { throw ParolaError.modelNotFound(variant) }
        guard isInstalled(variant) else { return false }
        return try HuggingFaceDownloader.check(
            installedURL(for: source), repo: source.huggingFaceRepo, revision: source.pin?.revision ?? "main"
        ) == .whole
    }

    /// Lets the models read as installed again whose check a quit cut short before any file had failed.
    public func endUnfinishedChecks() {
        for variant in ModelCatalog.all {
            let folder = installedURL(for: variant.downloadSource)
            let sidecar = try? DownloadSidecar.read(at: folder.appendingPathComponent(HuggingFaceDownloader.sidecarFilename))
            if sidecar?.nothingFailed == true { try? HuggingFaceDownloader.discardUnfinished(at: folder) }
        }
    }

    /// Dates the last time a model was loaded to be used, by any program that shares the folder.
    func noteUse(of variant: String, at date: Date = Date()) {
        let marker = lastUseMarker(of: variant)
        if (try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: marker.path)) == nil {
            FileManager.default.createFile(atPath: marker.path, contents: nil, attributes: [.modificationDate: date])
        }
    }

    /// When a model was last loaded to be used; nil when nothing has kept count.
    public func lastUse(of variant: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: lastUseMarker(of: variant).path))?[.modificationDate] as? Date
    }

    /// The count starts now for a model from before it was kept, which may have been in use until today.
    public func startCountingUses(on date: Date = Date()) {
        for variant in ModelCatalog.all where lastUse(of: variant.id) == nil && isInstalled(variant.id) {
            noteUse(of: variant.id, at: date)
        }
    }

    private func lastUseMarker(of variant: String) -> URL {
        installedURL(for: variant).appendingPathComponent(".parola-last-used")
    }

    /// Gives back the space of a download the person gave up on, once it has let go of the folder. A model that was here before stays.
    public func discardUnfinishedDownload(variant: String) async throws {
        guard let source = ModelCatalog.shippedVariant(id: variant)?.downloadSource else { return }
        try await downloadGate.serialized(variant) {
            let folder = self.installedURL(for: source)
            guard !Self.isHeldByAnotherProgram(folder) else {
                throw ParolaError.modelDownloadFailed(variant, underlying: FixedFailureText.modelFetchedElsewhere)
            }
            try HuggingFaceDownloader.discardUnfinished(at: folder)
        }
    }

    /// Tells other programs that share the models folder that this one writes into `folder`, until the descriptor is closed.
    static func hold(_ folder: URL) -> Int32 {
        let descriptor = open(folder.path, O_RDONLY | O_CLOEXEC)
        if descriptor >= 0 { _ = flock(descriptor, LOCK_SH | LOCK_NB) }
        return descriptor
    }

    /// Asked from within the gate, so no download of this program's own holds it.
    static func isHeldByAnotherProgram(_ folder: URL) -> Bool {
        let descriptor = open(folder.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        return flock(descriptor, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }

    func checkFolderIsHere(for variant: String) throws {
        guard folderIsAway else { return }
        ParolaLog.notice(.models, "download refused: the models folder is out of reach")
        throw ParolaError.modelDownloadFailed(variant, underlying: FixedFailureText.modelsFolderAway)
    }

    /// Refuses before anything is fetched or created: only the bytes the install folder doesn't hold yet count, plus the spare.
    private func checkRoomForDownload(variant: String) throws {
        guard let entry = ModelCatalog.shippedVariant(id: variant), entry.sizeBytes > 0 else { return }
        let held = Int64(sizeOnDisk(at: installedURL(for: entry.downloadSource)) ?? 0)
        let needed = max(0, entry.sizeBytes - held) + Self.spareDiskBytes
        try checkRoom(needing: needed, for: entry.displayName, logging: [.model: .safe(ModelToken(variant))])
    }

    func checkRoom(needing needed: Int64, for name: String, logging fields: [LogField: LogValue]) throws {
        guard let space = diskSpace(), space.freeBytes < needed else { return }
        ParolaLog.notice(
            .models, "download refused for lack of room",
            fields.merging([.bytes: .bytes(space.freeBytes)]) { $1 }
        )
        throw ParolaError.notEnoughDiskSpace(
            model: name, neededBytes: needed, freeBytes: space.freeBytes, volume: space.volumeName
        )
    }

    private static func catalogSizeFields(_ variant: String) -> [LogField: LogValue] {
        guard let size = ModelCatalog.shippedVariant(id: variant)?.sizeBytes else { return [:] }
        return [.bytes: .bytes(size)]
    }

    package func checkDownloadsAllowed() throws {
        if managedConfiguration.disableModelDownloads {
            ParolaLog.notice(.models, "download blocked by policy")
            throw ParolaError.policyRestricted(FixedFailureText.modelDownloadsDisabled)
        }
    }

    private func checkDownloadPolicy(variant: String) throws {
        try checkDownloadsAllowed()
        if let entry = ModelCatalog.shippedVariant(id: variant),
           let allowed = managedConfiguration.allowedEngines,
           !allowed.contains(entry.engineID) {
            ParolaLog.notice(.models, "download blocked by policy for \(entry.engineID)")
            throw ParolaError.policyRestricted(
                FixedFailureText.engineDisabled(entry.engineID.displayName)
            )
        }
    }

    private func downloadNow(
        variant: String,
        progress: (@Sendable (Double) -> Void)?,
        registry: EngineRegistry,
        urlSession: URLSession
    ) async throws -> URL {
        if isInstalled(variant) {
            progress?(1.0)
            return installedURL(for: variant)
        }
        let source = ModelCatalog.shippedVariant(id: variant)?.downloadSource ?? ModelDownloadSource(
            huggingFaceRepo: "argmaxinc/whisperkit-coreml",
            subpath: variant
        )
        let engineID = ModelCatalog.shippedVariant(id: variant)?.engineID ?? .whisperKit
        var downloader = await registry.downloader(for: engineID)
        // Only bootstrap a registry nobody has populated: register(engineID:) replaces the whole
        // entry, so seeding built-ins over a caller's own engines would swap out their factory too.
        if downloader == nil, await registry.registeredEngines().isEmpty {
            await ParolaCoreBootstrap.registerBuiltInEngines(registry: registry)
            downloader = await registry.downloader(for: engineID)
        }
        if let downloader {
            return try await downloadViaRegistry(
                downloader,
                variant: variant,
                engineID: engineID,
                name: source.downloadName(defaultingTo: variant),
                source: source,
                progress: progress
            )
        }
        // The generic snapshot only reproduces WhisperKit's repo-per-subpath layout. Taking it for
        // another engine downloads a directory that engine will never read, so refuse instead.
        guard engineID == .whisperKit else {
            ParolaLog.error(.models, "no downloader registered for \(engineID)")
            throw ParolaError.engineNotRegistered(engineID.rawValue)
        }
        return try await downloadViaHuggingFace(
            variant: variant,
            source: source,
            progress: progress,
            urlSession: urlSession
        )
    }

    /// Wraps an engine-supplied downloader in the same sidecar protocol the HuggingFace path
    /// uses, so an interrupted fetch is never mistaken for an installed model.
    private func downloadViaRegistry(
        _ downloader: EngineRegistry.Downloader,
        variant: String,
        engineID: EngineID,
        name: String,
        source: ModelDownloadSource,
        progress: (@Sendable (Double) -> Void)?
    ) async throws -> URL {
        let startedAt = ContinuousClock.now
        let destination = installedURL(for: source)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let held = Self.hold(destination)
        defer { close(held) }
        let sidecar = destination.appendingPathComponent(HuggingFaceDownloader.sidecarFilename)
        try? HuggingFaceDownloader.markStarted(at: destination, repo: source.huggingFaceRepo)
        let result: URL
        do {
            result = try await downloader(name, self, progress)
        } catch {
            if isCancellation(error) { throw CancellationError() }
            ParolaLog.error(
                .models,
                "download failed",
                [
                    .model: .safe(ModelToken(variant)),
                    .engine: .safe(engineID),
                    .elapsed: .duration(startedAt.duration(to: .now)),
                    .error: .error(error),
                ]
            )
            throw error
        }
        // WhisperKit's HubApi returns success when cancelled between files; keep the sidecar then.
        try Task.checkCancellation()
        try? FileManager.default.removeItem(at: sidecar)
        // Engine downloaders report their own coarse fractions and rarely end at 1.0.
        progress?(1.0)
        ParolaLog.info(
            .models,
            "download finished for \(ModelToken(variant))",
            self.installedSizeFields(at: result, startedAt: startedAt)
        )
        return result
    }

    /// Walks the finished install, so it only runs when the fields autoclosure is evaluated.
    private func installedSizeFields(
        at url: URL,
        startedAt: ContinuousClock.Instant
    ) -> [LogField: LogValue] {
        var fields: [LogField: LogValue] = [.elapsed: .duration(startedAt.duration(to: .now))]
        if let bytes = sizeOnDisk(at: url) { fields[.bytes] = .bytes(Int64(bytes)) }
        return fields
    }

    private func downloadViaHuggingFace(
        variant: String,
        source: ModelDownloadSource,
        progress: (@Sendable (Double) -> Void)?,
        urlSession: URLSession
    ) async throws -> URL {
        let startedAt = ContinuousClock.now
        let destination = installedURL(for: source)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        // A directory left over from an earlier attempt gets a sidecar too: without one, an
        // interrupted retry would leave a half-filled directory reporting as installed.
        try? HuggingFaceDownloader.markStarted(at: destination, repo: source.huggingFaceRepo)
        let held = Self.hold(destination)
        defer { close(held) }
        do {
            try await HuggingFaceDownloader.snapshot(
                repo: source.huggingFaceRepo,
                subpath: source.subpath.isEmpty ? nil : source.subpath,
                destination: destination,
                urlSession: urlSession,
                progress: progress
            )
            progress?(1.0)
            return destination
        } catch {
            if isCancellation(error) { throw CancellationError() }
            ParolaLog.error(
                .models,
                "download failed",
                [
                    .model: .safe(ModelToken(variant)),
                    .elapsed: .duration(startedAt.duration(to: .now)),
                    .error: .error(error),
                ]
            )
            throw ModelDownloadFailure.wrapping(error, model: variant)
        }
    }

    /// Removes the directory a variant is installed in now. Copies an earlier release left
    /// elsewhere survive — `deleteLeftovers(variant:)` clears those. An added model goes to the Trash instead.
    public func delete(variant: String) throws {
        if ModelCatalog.shippedVariant(id: variant) == nil, addedModelURL(named: variant) != nil {
            try removeAddedModel(named: variant)
            return
        }
        try remove([installedURL(for: variant)], describedBy: variant)
    }

    /// Removes the directories an earlier release installed a variant into, leaving the current
    /// install in place.
    public func deleteLeftovers(variant: String) throws {
        try deleteLeftovers(variant: variant, among: ModelCatalog.all)
    }

    func deleteLeftovers(variant: String, among catalog: [ModelVariant]) throws {
        let superseded = catalog.first { $0.id == variant }
            .map { supersededURLs(for: $0.downloadSource, among: catalog) } ?? []
        try remove(superseded, describedBy: variant)
    }

    /// Clears the earlier copies of a variant once the folder it lives in now has loaded. A live folder, one in `inUse` and anything outside the store stay; a copy that won't delete is logged and left for the Delete button.
    @discardableResult
    func reclaimSupersededCopies(of variant: String, keeping inUse: [URL] = []) -> [URL] {
        guard let entry = ModelCatalog.shippedVariant(id: variant), isInstalled(variant) else { return [] }
        let storePath = Self.comparablePath(modelsDirectory)
        let busyPaths = inUse.map(Self.comparablePath)
        var removed: [URL] = []
        for url in supersededURLs(for: entry.downloadSource) {
            let path = Self.comparablePath(url)
            guard path.hasPrefix(storePath + "/"),
                  !busyPaths.contains(where: { Self.overlap($0, path) }),
                  FileManager.default.fileExists(atPath: url.path)
            else { continue }
            do {
                try FileManager.default.removeItem(at: url)
                removed.append(url)
            } catch {
                ParolaLog.error(
                    .models,
                    "could not remove the earlier copy of \(ModelToken(variant))",
                    [.error: .error(error)]
                )
            }
        }
        return removed
    }

    func remove(_ urls: [URL], describedBy variant: String) throws {
        let targets = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !targets.isEmpty else {
            throw ParolaError.modelNotFound(variant)
        }
        for url in targets {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                ParolaLog.error(
                    .models,
                    "delete failed for \(ModelToken(variant))",
                    [.error: .error(error)]
                )
                throw ParolaError.ioError("Failed to delete \(variant): \(error.localizedDescription)")
            }
        }
    }

    public func sizeOnDisk(_ variant: String) -> Int? {
        sizeOnDisk(at: installedURL(for: variant))
    }

    /// Bytes under a model directory. Walks the whole tree, so callers keep it off the main thread.
    public func sizeOnDisk(at url: URL) -> Int? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return directorySize(url)
    }

    private func directorySize(_ url: URL) -> Int? {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]
        ) else { return nil }
        var total = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]) {
                total += values.totalFileAllocatedSize ?? values.fileSize ?? 0
            }
        }
        return total
    }
}

/// Serializes downloads per model id so two callers (say, the Settings download button and a
/// transcribe-triggered auto-download) never write the same model directory at once.
package actor DownloadGate {
    private var busy: Set<String> = [] {
        didSet { busyNow.withLock { [busy] in $0 = busy } }
    }
    private let busyNow = OSAllocatedUnfairLock(initialState: Set<String>())
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    package init() {}

    package nonisolated func isBusy(with key: String) -> Bool {
        busyNow.withLock { $0.contains(key) }
    }

    package func serialized<T: Sendable>(
        _ key: String,
        _ body: @Sendable () async throws -> T
    ) async throws -> T {
        while busy.contains(key) {
            try Task.checkCancellation()
            // On cancel, wake every waiter for this key: the cancelled one re-loops into the
            // check above and throws; the rest re-queue.
            await withTaskCancellationHandler {
                await withCheckedContinuation { waiters[key, default: []].append($0) }
            } onCancel: {
                Task { await self.wakeWaiters(for: key) }
            }
        }
        busy.insert(key)
        defer {
            busy.remove(key)
            wakeWaiters(for: key)
        }
        return try await body()
    }

    private func wakeWaiters(for key: String) {
        let queue = waiters.removeValue(forKey: key) ?? []
        for waiter in queue { waiter.resume() }
    }
}
