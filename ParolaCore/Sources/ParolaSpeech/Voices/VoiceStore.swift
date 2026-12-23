import Foundation
import ParolaCore

/// Downloads, measures and deletes the neural voice packs under `<models folder>/voices/`, a root outside
/// ModelStore's own scan roots. A pack counts as installed when every file it declares is there, no
/// interrupted download is left beside them, and the revision marker equals the catalog pin.
public struct VoiceStore: Sendable {
    public enum Failure: Error, Hashable, Sendable {
        case nothingToDownload(pack: String)
        case licenceNotAcknowledged(pack: String)
        case notEnoughSpace(needed: Int64, available: Int64)
        case downloadFailed(pack: String, reason: String)
        case removalFailed(pack: String, reason: String)
    }

    public typealias Progress = @Sendable (Double) -> Void

    package typealias Downloader = @Sendable (VoiceDownloadPart, URL, @escaping Progress) async throws -> Void

    private static let spaceMargin = 0.10
    private static let revisionFilename = ".parola-revision"

    public let root: URL

    private let modelStore: ModelStore
    private let gate: DownloadGate
    private let download: Downloader
    private let freeSpace: @Sendable (URL) -> Int64?
    private let isLicenceAcknowledged: @Sendable (VoicePack) -> Bool
    private let evict: @Sendable (String) async -> Void

    public init(
        modelStore: ModelStore = .shared,
        isLicenceAcknowledged: @escaping @Sendable (VoicePack) -> Bool,
        evict: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        self.init(
            modelStore: modelStore,
            isLicenceAcknowledged: isLicenceAcknowledged,
            evict: evict,
            download: Self.downloadFromHuggingFace,
            freeSpace: Self.availableBytes
        )
    }

    package init(
        modelStore: ModelStore,
        isLicenceAcknowledged: @escaping @Sendable (VoicePack) -> Bool,
        evict: @escaping @Sendable (String) async -> Void,
        download: @escaping Downloader,
        freeSpace: @escaping @Sendable (URL) -> Int64?
    ) {
        self.modelStore = modelStore
        self.root = modelStore.directory.appendingPathComponent("voices", isDirectory: true)
        self.gate = DownloadGate()
        self.isLicenceAcknowledged = isLicenceAcknowledged
        self.evict = evict
        self.download = download
        self.freeSpace = freeSpace
    }

    // MARK: - Locations

    public func installURL(of part: VoiceDownloadPart) -> URL {
        root.appendingPathComponent(part.installDirectory, isDirectory: true)
    }

    /// The folder a part's repo paths land in, and where its revision marker sits.
    public func contentURL(of part: VoiceDownloadPart) -> URL {
        let install = installURL(of: part)
        return part.contentSubdirectory.isEmpty
            ? install
            : install.appendingPathComponent(part.contentSubdirectory, isDirectory: true)
    }

    // MARK: - State

    public func isInstalled(_ pack: VoicePack) -> Bool {
        pack.parts.allSatisfy(hasInstalled)
    }

    /// What an earlier download left of a pack that isn't whole; nil when there is nothing to go on from.
    public func incomplete(_ pack: VoicePack) -> IncompleteModel? {
        guard !isInstalled(pack) else { return nil }
        let reasons = pack.parts.filter { !hasInstalled($0) }.compactMap { part in
            holdsOtherRevision(part) ? .outdated : HuggingFaceDownloader.incompleteReason(at: contentURL(of: part))
        }
        guard let reason = reasons.first(where: { $0 != .interrupted }) ?? reasons.first else { return nil }
        return IncompleteModel(reason: reason, heldBytes: Int64(sizeOnDisk(pack)), isComing: gate.isBusy(with: pack.id))
    }

    public func installedPacks() -> [VoicePack] {
        VoiceCatalog.packs.filter(isInstalled)
    }

    public func sizeOnDisk(_ pack: VoicePack) -> Int {
        pack.parts.reduce(0) { $0 + (modelStore.sizeOnDisk(at: installURL(of: $1)) ?? 0) }
    }

    /// Folders an earlier pin installed into that no live install overlaps. They are listed, never deleted by Parola on its own.
    public func supersededFolders(in packs: [VoicePack] = VoiceCatalog.packs) -> [URL] {
        let live = packs.flatMap(\.parts).map { Self.comparablePath(installURL(of: $0)) }
        return packs.flatMap(\.supersededInstallDirectories)
            .map { root.appendingPathComponent($0, isDirectory: true) }
            .filter { url in
                let path = Self.comparablePath(url)
                let overlaps = live.contains { $0 == path || $0.hasPrefix(path + "/") || path.hasPrefix($0 + "/") }
                return !overlaps && FileManager.default.fileExists(atPath: url.path)
            }
    }

    // MARK: - Download and delete

    public func download(_ pack: VoicePack, progress: Progress? = nil) async throws {
        guard !pack.parts.isEmpty else { throw Failure.nothingToDownload(pack: pack.id) }
        if isInstalled(pack) {
            progress?(1)
            return
        }
        try modelStore.checkDownloadsAllowed()
        if pack.licence?.requiresAcknowledgement == true, !isLicenceAcknowledged(pack) {
            ParolaLog.notice(.readAloud, "voice download refused until the licence is accepted for \(VoicePackToken(pack))")
            throw Failure.licenceNotAcknowledged(pack: pack.id)
        }
        try await gate.serialized(pack.id) {
            try await downloadNow(pack, progress: progress)
        }
    }

    /// Gives back the space of a download the person gave up on, once it has let go of the folders.
    public func discardUnfinishedDownload(_ pack: VoicePack) async throws {
        try await gate.serialized(pack.id) {
            for part in pack.parts { try HuggingFaceDownloader.discardUnfinished(at: contentURL(of: part)) }
        }
    }

    public func delete(_ pack: VoicePack) async throws {
        guard !pack.parts.isEmpty else { return }
        try await gate.serialized(pack.id) {
            await evict(pack.id)
            removeInterruptedDeletes(of: pack)
            for part in pack.parts {
                try remove(installURL(of: part), pack: pack)
            }
            ParolaLog.info(.readAloud, "voice pack deleted: \(VoicePackToken(pack))", [.engine: .safe(pack.engine)])
        }
    }

    private func downloadNow(_ pack: VoicePack, progress: Progress?) async throws {
        if isInstalled(pack) {
            progress?(1)
            return
        }
        removeInterruptedDeletes(of: pack)
        try checkSpace(for: pack)
        let total = max(1, pack.parts.reduce(Int64(0)) { $0 + $1.sizeBytes })
        var finished: Int64 = 0
        ParolaLog.info(
            .readAloud, "voice download starting for \(VoicePackToken(pack))",
            [.engine: .safe(pack.engine), .bytes: .bytes(pack.sizeBytes)]
        )
        for part in pack.parts {
            if hasInstalled(part) {
                finished += part.sizeBytes
                continue
            }
            if holdsOtherRevision(part) {
                await evict(pack.id)
            }
            let base = Double(finished) / Double(total)
            let share = Double(part.sizeBytes) / Double(total)
            do {
                try await download(part, contentURL(of: part)) { fraction in
                    progress?(min(1, base + share * fraction))
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as ParolaError {
                if case .policyRestricted = error { throw error }
                throw fail(pack, error)
            } catch {
                throw fail(pack, error)
            }
            removeLeftovers(of: part, pack: pack)
            finished += part.sizeBytes
        }
        progress?(1)
        ParolaLog.info(.readAloud, "voice download finished for \(VoicePackToken(pack))", [.engine: .safe(pack.engine)])
    }

    private func fail(_ pack: VoicePack, _ error: any Error) -> Failure {
        ParolaLog.error(
            .readAloud, "voice download failed for \(VoicePackToken(pack))",
            [.engine: .safe(pack.engine), .error: .error(error)]
        )
        return .downloadFailed(pack: pack.id, reason: ModelDownloadFailure.reason(for: error))
    }

    private func checkSpace(for pack: VoicePack) throws {
        let held = min(pack.sizeBytes, Int64(sizeOnDisk(pack)))
        let needed = pack.sizeBytes - held + Int64(Double(pack.sizeBytes) * Self.spaceMargin)
        guard let available = freeSpace(root), available < needed else { return }
        ParolaLog.notice(
            .readAloud, "voice download refused for lack of space: \(VoicePackToken(pack))",
            [.bytes: .bytes(needed)]
        )
        throw Failure.notEnoughSpace(needed: needed, available: available)
    }

    /// A finished install of another revision; the new pin downloads beside it, and `removeLeftovers` clears what only the old one named.
    private func holdsOtherRevision(_ part: VoiceDownloadPart) -> Bool {
        let marker = contentURL(of: part).appendingPathComponent(Self.revisionFilename)
        guard let data = FileManager.default.contents(atPath: marker.path),
              let revision = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return false }
        return !revision.isEmpty && revision != part.revision
    }

    /// Removes what an earlier pin named that this one no longer reads; anything else in the folder stays.
    private func removeLeftovers(of part: VoiceDownloadPart, pack: VoicePack) {
        removeQuietly(Self.superseded(by: part), of: part, pack: pack)
    }

    /// Deletes what an earlier pin installed that the catalog's pin no longer reads, in every pack, and nothing else. Each pack
    /// waits for its own download or delete to finish first. Run at launch off the main actor; a delete that fails is logged
    /// and tried again at the next launch.
    public func removeSupersededFiles() async {
        for pack in VoiceCatalog.packs {
            for part in pack.parts where !part.supersededInclude.isEmpty {
                _ = try? await gate.serialized(pack.id) {
                    removeQuietly(Self.superseded(by: part), of: part, pack: pack)
                }
            }
        }
    }

    private static func superseded(by part: VoiceDownloadPart) -> [String] {
        part.supersededInclude.compactMap { entry -> String? in
            let path = entry.hasSuffix("/") ? String(entry.dropLast()) : entry
            let read = part.include.contains { current in
                current == entry || current.hasPrefix(path + "/") || (current.hasSuffix("/") && path.hasPrefix(current))
            }
            return read ? nil : path
        }
    }

    private func removeQuietly(_ paths: [String], of part: VoiceDownloadPart, pack: VoicePack) {
        let content = contentURL(of: part)
        for path in paths {
            let url = content.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                ParolaLog.notice(.readAloud, "an earlier voice file stayed for \(VoicePackToken(pack))", [.error: .error(error)])
            }
        }
    }

    private static let deletingMarker = "-deleting-"

    /// Renames the folder to a hidden sibling first, so the pack stops counting as installed in one step before any file goes.
    private func remove(_ url: URL, pack: VoicePack) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let sibling = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent)\(Self.deletingMarker)\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.moveItem(at: url, to: sibling)
            try FileManager.default.removeItem(at: sibling)
        } catch {
            throw Failure.removalFailed(pack: pack.id, reason: error.localizedDescription)
        }
    }

    private func removeInterruptedDeletes(of pack: VoicePack) {
        let fileManager = FileManager.default
        for parent in Set(pack.parts.map { installURL(of: $0).deletingLastPathComponent() }) {
            let names = (try? fileManager.contentsOfDirectory(atPath: parent.path)) ?? []
            for name in names where name.hasPrefix(".") && name.contains(Self.deletingMarker) {
                try? fileManager.removeItem(at: parent.appendingPathComponent(name))
            }
        }
    }

    private func hasInstalled(_ part: VoiceDownloadPart) -> Bool {
        let content = contentURL(of: part)
        guard HuggingFaceDownloader.installedRevision(at: content) == part.revision,
              HuggingFaceDownloader.holdsEveryFile(at: content) else { return false }
        return part.include.allSatisfy { Self.isPresent($0, under: content) }
    }

    private static func isPresent(_ entry: String, under content: URL) -> Bool {
        let fm = FileManager.default
        if entry.hasSuffix("/") {
            let directory = content.appendingPathComponent(String(entry.dropLast()), isDirectory: true)
            return ((try? fm.contentsOfDirectory(atPath: directory.path))?.isEmpty == false)
        }
        return fm.fileExists(atPath: content.appendingPathComponent(entry).path)
    }

    private static func comparablePath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
    }

    // MARK: - Defaults

    private static let downloadFromHuggingFace: Downloader = { part, destination, progress in
        try await HuggingFaceDownloader.snapshot(
            repo: part.repo, revision: part.revision, include: part.include, to: destination, progress: progress
        )
    }

    private static let availableBytes: @Sendable (URL) -> Int64? = { url in
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.path != "/" {
            probe.deleteLastPathComponent()
        }
        return DiskSpace.freeBytes(at: probe)
    }
}
