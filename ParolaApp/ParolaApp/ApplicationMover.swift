import Foundation

/// Puts a Parola bundle into an Applications folder without ever leaving less than it found: the copy already there goes to the Trash only once the new one is whole.
struct ApplicationMover: Sendable {
    static let installedName = "Parola.app"
    static let quarantine = "com.apple.quarantine"

    var trash: @Sendable (URL) throws -> URL?

    static let system = ApplicationMover { url in
        var trashed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        return trashed as URL?
    }

    /// The copy is whole beside the old one before the old one goes to the Trash; a failure up to the rename leaves the folder as it was.
    func install(_ bundle: URL, into folder: URL) throws -> URL {
        let fileManager = FileManager.default
        let destination = folder.appendingPathComponent(Self.installedName, isDirectory: true)
        let temporary = folder.appendingPathComponent(".\(Self.installedName).moving-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.copyItem(at: bundle, to: temporary)
            Self.removeQuarantine(from: temporary)
            var replaced: URL?
            if fileManager.fileExists(atPath: destination.path) { replaced = try trash(destination) }
            do {
                try fileManager.moveItem(at: temporary, to: destination)
            } catch {
                if let replaced { try? fileManager.moveItem(at: replaced, to: destination) }
                throw error
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
        return destination
    }

    /// Leaving Downloads can raise macOS's folder prompt, so a refusal is fine; a disk image is read-only and stays.
    func trashOriginal(_ bundle: URL) {
        let values = try? bundle.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        guard values?.volumeIsReadOnly != true else { return }
        _ = try? trash(bundle)
    }

    /// A copy that kept the mark is translocated again on its next launch.
    static func removeQuarantine(from bundle: URL) {
        removexattr(bundle.path, quarantine, XATTR_NOFOLLOW)
        guard let walker = FileManager.default.enumerator(at: bundle, includingPropertiesForKeys: nil) else { return }
        for case let item as URL in walker {
            removexattr(item.path, quarantine, XATTR_NOFOLLOW)
        }
    }
}
