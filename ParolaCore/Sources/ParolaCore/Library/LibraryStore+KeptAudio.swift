import Foundation

/// The audio the person chose to keep, and what the disk says right before audio goes by age.
extension LibraryStore {
    /// In a file of its own, not in the manifests: an older Parola rewrites a manifest without the keys it doesn't know.
    nonisolated var keptAudioURL: URL { libraryURL.appendingPathComponent("audio-kept.json") }

    /// Why audio that would go by age stays: the entry is kept, pinned or holds a favorite, or it changed since it was judged.
    public struct AudioStays: Error, Equatable, Sendable {}

    /// The entries whose audio is to stay whatever its age; nil when the list can't be read, which means any of them may be on it.
    public func keptAudio() -> Set<LibraryEntry.ID>? {
        try? readKeptAudio()
    }

    /// Adds the entries to the audio to keep, or takes them off. A list that can't be read is left as it is, and the error thrown.
    public func setKeepsAudio(_ keeps: Bool, for ids: [LibraryEntry.ID]) throws {
        let before = try readKeptAudio()
        let after = keeps ? before.union(ids) : before.subtracting(ids)
        guard after != before else { return }
        try JSONEncoder().encode(after.sorted()).write(to: keptAudioURL, options: .atomic)
    }

    private func readKeptAudio() throws -> Set<LibraryEntry.ID> {
        do {
            return Set(try JSONDecoder().decode([LibraryEntry.ID].self, from: Data(contentsOf: keptAudioURL)))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    /// Whether a Recently Deleted copy made from the entry still holds audio; nil when Recently Deleted couldn't be read.
    public func replacedCopiesHoldAudio(of id: LibraryEntry.ID) async -> Bool? {
        await listDeletedIfRead().map { deleted in
            deleted.contains { $0.replacedBy?.entryID == id && $0.audioDeletedAt == nil && $0.manifest.audioFilename != nil }
        }
    }

    /// `manifest` is the entry's as the disk holds it now; only the day it was last opened may differ from the one it was judged by.
    func checkGoesByAge(_ id: LibraryEntry.ID, manifest: ParolaDocument.Manifest, judged: ParolaDocument.Manifest) throws {
        var judged = judged
        judged.lastOpenedAt = manifest.lastOpenedAt
        guard manifest == judged, !manifest.pinned, manifest.favoriteSegments.isEmpty, keptAudio()?.contains(id) == false else {
            throw AudioStays()
        }
    }
}
