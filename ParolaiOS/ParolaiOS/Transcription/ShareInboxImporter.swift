import Foundation
import ParolaCore
import os

/// Brings what the share extension left in the App Group into the library, one file at a time.
@MainActor
final class ShareInboxImporter {
    static let maxAttempts = 2
    private let logger = Logger(subsystem: "app.parola.ParolaiOS", category: "ShareInbox")

    private let library: LibraryStore
    private let coordinator: TranscriptionCoordinator
    private let background: BackgroundRunController?
    private var isImporting = false
    private var importAgain = false
    var onExistingEntry: (@MainActor (LibraryEntry.ID) -> Void)?
    var onGaveUp: (@MainActor (String) -> Void)?
    var digest: @Sendable (URL) async -> String? = { await SourceDigest.digest(of: $0) }

    init(library: LibraryStore, coordinator: TranscriptionCoordinator, background: BackgroundRunController? = nil) {
        self.library = library
        self.coordinator = coordinator
        self.background = background
    }

    func importPending(from root: URL) async {
        if isImporting {
            importAgain = true
            return
        }
        isImporting = true
        defer { isImporting = false }
        repeat {
            importAgain = false
            await drain(root)
        } while importAgain
    }

    private func drain(_ root: URL) async {
        let items = ShareInbox.pending(root: root)
        guard !items.isEmpty else { return }
        background?.beginBatch(count: items.count)
        defer {
            background?.endBatch()
            coordinator.sharedFilesInLine = 0
        }
        for (index, queued) in items.enumerated() {
            coordinator.sharedFilesInLine = items.count - index
            if background?.batchHasStopped == true { return }
            guard queued.info.attempts < Self.maxAttempts else {
                await giveUp(queued, digest: "")
                background?.skipItem()
                continue
            }
            // Hashing a huge file can end the app as well, so it counts as a try until it is over.
            guard let hashing = ShareInbox.beginAttempt(queued) else { return couldNotCount() }
            let digest = await digest(queued.audio)
            var item = ShareInbox.giveBackAttempt(hashing) ?? hashing
            if await dropIfImported(item, digest: digest) {
                background?.skipItem()
                continue
            }
            await coordinator.waitUntilIdle()
            // What ran meanwhile may have been the same file.
            if await dropIfImported(item, digest: digest) {
                background?.skipItem()
                continue
            }
            await coordinator.waitUntilIdle()
            if background?.batchHasStopped == true { return }
            guard let started = ShareInbox.beginAttempt(item) else { return couldNotCount() }
            item = started
            coordinator.sharedFilesInLine = items.count - index - 1
            switch await coordinator.transcribeImportedFile(at: item.audio, digest: digest) {
            case .saved:
                ShareInbox.remove(item)
            case .landed:
                ShareInbox.remove(item)
            case .failed(let transient):
                if transient {
                    _ = ShareInbox.giveBackAttempt(item)
                    return
                }
                if item.info.attempts >= Self.maxAttempts { await giveUp(item, digest: digest ?? "") }
            case .stopped, .cancelled, .blocked:
                _ = ShareInbox.giveBackAttempt(item)
                return
            }
        }
    }

    private func couldNotCount() {
        logger.error("Could not record an attempt for a shared file; leaving it in the Inbox")
    }

    private func dropIfImported(_ item: ShareInboxItem, digest: String?) async -> Bool {
        guard let digest, let existing = await library.findEntry(digest: digest) else { return false }
        ShareInbox.remove(item)
        onExistingEntry?(existing.id)
        return true
    }

    /// With an empty digest the library takes the file without reading it, which may be what ended the app.
    private func giveUp(_ item: ShareInboxItem, digest: String) async {
        let name = item.audio.deletingPathExtension().lastPathComponent
        guard await coordinator.landUntranscribed(audio: item.audio, digest: digest) != nil else { return }
        ShareInbox.remove(item)
        onGaveUp?(name)
    }
}

extension AppModel {
    func requeueInterruptedImports() {
        guard let root = ShareInbox.defaultRoot else { return }
        TranscriptionCoordinator.requeueImportCopies(into: root)
    }

    func importShareInbox() async {
        guard settings.onboardingComplete, let root = ShareInbox.defaultRoot else { return }
        await shareInboxImporter.importPending(from: root)
    }
}
