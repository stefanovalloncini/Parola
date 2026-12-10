import Foundation

/// When an entry's recording was trimmed, how much went, and the Recently Deleted copy that holds it as it was.
public struct TrimStamp: Codable, Sendable, Equatable {
    public var at: Date
    public var removedSeconds: Double
    public var originalEntryID: String

    public init(at: Date, removedSeconds: Double, originalEntryID: String) {
        self.at = at
        self.removedSeconds = removedSeconds
        self.originalEntryID = originalEntryID
    }
}

/// On a Recently Deleted copy that a trim or a restore made: the entry whose content it was, and the content that
/// took its place there.
public struct ReplacedContent: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// The entry as it was before a trim.
        case beforeTrim
        /// The trimmed entry, moved aside when its original came back.
        case afterTrim

        public var opposite: Kind {
            switch self {
            case .beforeTrim: .afterTrim
            case .afterTrim: .beforeTrim
            }
        }
    }

    public var entryID: String
    /// The `contentID` the entry carries once the swap that made this copy is done.
    public var contentID: UUID
    public var kind: Kind
    /// False from when the copy is listed until the swap lands; a copy left uncommitted is settled at the next launch.
    public var committed: Bool

    public init(entryID: String, contentID: UUID, kind: Kind, committed: Bool) {
        self.entryID = entryID
        self.contentID = contentID
        self.kind = kind
        self.committed = committed
    }
}

extension LibraryEntry {
    public var trimmed: TrimStamp? { manifest.trimmed }

    public var replacedBy: ReplacedContent? { manifest.replacedBy }
}

extension ParolaDocument {
    /// Takes the link to the entry a Recently Deleted copy came from out of a copy of a library bundle.
    public static func dropReplacedContent(at bundleURL: URL) throws {
        try updateManifestIfChanged(at: bundleURL) { $0.replacedBy = nil }
    }
}
