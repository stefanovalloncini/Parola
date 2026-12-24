import CryptoKit
import Foundation

/// The mark of an entry whose words are only its take's live text. It goes when a full transcription takes their place.
public struct LiveTextStamp: Codable, Sendable, Equatable {
    /// `EntryEdits.fingerprint` of what the entry held once it had landed. Nil when nothing vouches that nobody changed it.
    public var landed: String?

    public init(landed: String? = nil) {
        self.landed = landed
    }
}

extension LibraryEntry {
    /// Whether the entry's words are only its take's live text. False too on an entry written before the mark.
    public var holdsLiveText: Bool { manifest.liveText != nil }
}

extension EntryEdits {
    private struct Content: Encodable {
        var segments: [TranscriptSegment]
        var favorites: [Int]
        var notes: [String: String]
        var speakerAssignments: [String: UUID]
        var isTranslated: Bool
    }

    /// The same for the same content at every launch; nil when the content can't be encoded.
    var fingerprint: String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let content = Content(
            segments: segments, favorites: favorites.sorted(), notes: notes, speakerAssignments: speakerAssignments,
            isTranslated: isTranslated
        )
        guard let data = try? encoder.encode(content) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

extension LibraryStore {
    /// Writes down what an entry with live text held as it landed, so `untouchedLiveText` can tell at a later launch whether someone changed it.
    @discardableResult
    public func stampLiveText(of id: LibraryEntry.ID, landed: EntryEdits) async throws -> LibraryEntry {
        let bundleURL = try bundle(id)
        let fingerprint = await offActorIO { landed.fingerprint }
        try ParolaDocument.updateManifestIfChanged(at: bundleURL) { manifest in
            if manifest.liveText != nil { manifest.liveText = LiveTextStamp(landed: fingerprint) }
        }
        return try recacheEntry(at: bundleURL)
    }

    /// What the entry holds, while that is still its take's live text exactly as it landed; nil once something changed or when that can't be told.
    public func untouchedLiveText(of id: LibraryEntry.ID) async throws -> EntryEdits? {
        guard let landed = try makeEntry(bundleURL: bundle(id)).manifest.liveText?.landed else { return nil }
        let held = try await edits(of: id)
        let fingerprint = await offActorIO { held.fingerprint }
        return fingerprint == landed ? held : nil
    }
}
