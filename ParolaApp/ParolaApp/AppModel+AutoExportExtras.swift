import CryptoKit
import Foundation
import ParolaCore

extension AppModel {

    /// A take's audio goes to the Auto-Export folder in the format it was stored in; a file the user imported is theirs already,
    /// unless the watched folder it came from asks for a copy. The task says whether the copy was written; with no folder chosen it says no at once.
    func exportRecording(
        of entry: LibraryEntry, source: EntrySource, folderOptions: WatchedFolderOptions? = nil
    ) -> Task<Bool, Never>? {
        guard Self.copiesRecording(source: source, setting: settings.autoExportRecording, folderOptions: folderOptions) else { return nil }
        guard let folder = settings.autoExportFolder else { return Task { false } }
        let title = LibraryEntryDisplay.title(for: entry)
        let entryID = entry.id
        return Task { [weak self, library] in
            guard let loaded = try? await library.load(entryID), let audio = loaded.document.audioURL else { return false }
            guard case .resolved(let url, _) = await Self.resolve(folder) else {
                self?.noteAutoExport(.autoExportFolderUnavailable)
                return false
            }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try await Self.copyOwned(audio, into: url, named: title, tail: "", owner: "\(entryID).recording")
                return true
            } catch {
                ParolaLog.error(.export, "the recording could not be exported", [.error: .error(error)])
                self?.noteAutoExport(.autoExportFailed(error), key: Self.exportFailureKey(error))
                return false
            }
        }
    }

    nonisolated static func copiesRecording(source: EntrySource, setting: Bool, folderOptions: WatchedFolderOptions?) -> Bool {
        if let folderOptions { return folderOptions.exportsRecording }
        return setting && (source == .microphone || source == .systemAudio)
    }

    /// The saved transcript and its audio, as the Save As command writes them, under the entry's title. The task says whether it was written.
    func exportDocument(of entry: LibraryEntry) -> Task<Bool, Never>? {
        guard settings.autoExportDocument else { return nil }
        guard let folder = settings.autoExportFolder else { return Task { false } }
        let title = LibraryEntryDisplay.title(for: entry)
        let entryID = entry.id
        return Task { [weak self, library] in
            guard let loaded = try? await library.load(entryID) else { return false }
            guard case .resolved(let url, _) = await Self.resolve(folder) else {
                self?.noteAutoExport(.autoExportFolderUnavailable)
                return false
            }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let document = loaded.document
            do {
                try await OffMain.io {
                    try Self.writingDocument(document, into: url, named: title, owner: "\(entryID).document")
                }
                return true
            } catch {
                ParolaLog.error(.export, "the document could not be exported", [.error: .error(error)])
                self?.noteAutoExport(.autoExportFailed(error), key: Self.exportFailureKey(error))
                return false
            }
        }
    }

    nonisolated private static func writingDocument(
        _ document: ParolaDocument, into folder: URL, named title: String, owner: String
    ) throws {
        let target = ownedTarget(in: folder, base: exportFileBaseName(title), tail: "", fileExtension: "parola", owner: owner)
        let written = try ParolaDocument.write(
            transcript: document.transcript, audioURL: document.audioURL, to: target,
            titleOverride: title, titleSource: document.manifest.titleSource, entrySource: document.manifest.source,
            audioDeletedAt: document.manifest.audioDeletedAt
        )
        OutputMarker.mark(written, owner: owner)
    }

    func queueSummaryExport(_ summary: Summary, of entryID: LibraryEntry.ID) {
        let earlier = summaryExports
        summaryExports = Task { [weak self] in
            await earlier?.value
            await self?.exportSummary(summary, of: entryID)?.value
        }
    }

    func awaitSummaryExports() async {
        await summaryExports?.value
    }

    /// Runs whenever a summary lands, so a late one gets its file and a regenerated one replaces it.
    func exportSummary(_ summary: Summary, of entryID: LibraryEntry.ID) -> Task<Void, Never>? {
        guard settings.autoExportSummary || someWatchedFolderExportsSummary, let folder = settings.autoExportFolder else { return nil }
        var text = summary.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !summary.actionItems.isEmpty {
            text += "\n\n## " + String(localized: "Action Items") + "\n\n" + summary.actionItems.map { "- \($0)" }.joined(separator: "\n")
        }
        return Task { [weak self, library] in
            guard let loaded = try? await library.load(entryID), self?.writesSummary(of: loaded) == true else { return }
            guard case .resolved(let url, _) = await Self.resolve(folder) else {
                self?.noteAutoExport(.autoExportFolderUnavailable)
                return
            }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try await Self.writeSummaryFile(
                    Data((text + "\n").utf8), into: url, named: LibraryEntryDisplay.title(for: loaded.entry), entryID: entryID
                )
            } catch {
                ParolaLog.error(.export, "the summary could not be exported", [.error: .error(error)])
                self?.noteAutoExport(.autoExportFailed(error), key: Self.exportFailureKey(error))
            }
        }
    }

    private var someWatchedFolderExportsSummary: Bool {
        watchedFoldersIfWatching?.folders.contains { $0.options.exportsSummary == true } ?? false
    }

    /// A summary of a file from a watched folder follows that folder's choice, whenever it is made; any other follows Settings.
    func writesSummary(of loaded: LoadedEntry) -> Bool {
        guard let file = RunLanding.importedFile(of: loaded, library: library.libraryURL),
              let store = watchedFoldersIfWatching, let folder = store.folder(containing: file) else { return settings.autoExportSummary }
        return store.options(for: folder.id).writesSummary(setting: settings.autoExportSummary)
    }

    /// The file name an entry's title makes: the sidecar naming, so a slash or a leading dot can't escape the folder.
    nonisolated static func exportFileBaseName(_ title: String) -> String {
        SidecarSource(fileExtension: "", folder: URL(fileURLWithPath: "/"), baseName: title, owner: "").baseName
    }

    /// The first `name (n).ext` that is free or was written by `owner`; a file anyone else wrote stays as it is.
    nonisolated static func ownedTarget(in folder: URL, base: String, tail: String, fileExtension: String, owner: String) -> URL {
        let manager = FileManager.default
        for number in 1...1000 {
            let stem = number == 1 ? base : "\(base) (\(number))"
            let url = folder.appendingPathComponent(stem + tail).appendingPathExtension(fileExtension)
            if !manager.fileExists(atPath: url.path) || OutputMarker.owner(of: url) == owner { return url }
        }
        return folder.appendingPathComponent(base + tail + "-" + UUID().uuidString.prefix(8)).appendingPathExtension(fileExtension)
    }

    nonisolated static func copyOwned(_ source: URL, into folder: URL, named title: String, tail: String, owner: String) async throws {
        try await OffMain.io { try copyingOwned(source, into: folder, named: title, tail: tail, owner: owner) }
    }

    nonisolated private static func copyingOwned(
        _ source: URL, into folder: URL, named title: String, tail: String, owner: String
    ) throws {
        let target = ownedTarget(
            in: folder, base: exportFileBaseName(title), tail: tail, fileExtension: source.pathExtension, owner: owner
        )
        let manager = FileManager.default
        let staging = folder.appendingPathComponent(".\(UUID().uuidString).partial")
        do {
            try manager.copyItem(at: source, to: staging)
            OutputMarker.mark(staging, owner: owner)
            if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
            try manager.moveItem(at: staging, to: target)
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
    }

    nonisolated static func summaryOwnerPrefix(_ entryID: String) -> String { "\(entryID).summary:" }

    nonisolated static func writeSummaryFile(_ data: Data, into folder: URL, named title: String, entryID: String) async throws {
        try await OffMain.io { try writingSummaryFile(data, into: folder, named: title, entryID: entryID) }
    }

    /// The mark carries the hash and the name written, so a file the user edited, renamed or duplicated stays.
    nonisolated private static func writingSummaryFile(
        _ data: Data, into folder: URL, named title: String, entryID: String
    ) throws {
        let manager = FileManager.default
        let prefix = summaryOwnerPrefix(entryID)
        var ours: [URL] = []
        for name in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let url = folder.appendingPathComponent(name)
            guard let owner = OutputMarker.owner(of: url), owner.hasPrefix(prefix) else { continue }
            let parts = owner.dropFirst(prefix.count).split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, String(parts[1]) == name,
                  let current = try? Data(contentsOf: url), contentHash(current) == String(parts[0]) else { continue }
            ours.append(url)
        }
        let base = exportFileBaseName(title)
        var target = folder.appendingPathComponent(base + " – Summary").appendingPathExtension("md")
        var number = 2
        while manager.fileExists(atPath: target.path), !ours.contains(target) {
            target = folder.appendingPathComponent("\(base) (\(number)) – Summary").appendingPathExtension("md")
            number += 1
        }
        try data.write(to: target, options: .atomic)
        OutputMarker.mark(target, owner: prefix + contentHash(data) + ":" + target.lastPathComponent)
        for url in ours where url != target { try? manager.removeItem(at: url) }
    }

    nonisolated static func contentHash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
