import Foundation
import UniformTypeIdentifiers
import AVFoundation

struct ShareInboxInfo: Codable, Equatable, Sendable {
    var sourceApp: String?
    var date: Date
    /// Written before a run starts, so a run that crashes the app still counts.
    var attempts = 0

    init(sourceApp: String?, date: Date, attempts: Int = 0) {
        self.sourceApp = sourceApp
        self.date = date
        self.attempts = attempts
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sourceApp = try container.decodeIfPresent(String.self, forKey: .sourceApp)
        date = try container.decode(Date.self, forKey: .date)
        attempts = try container.decodeIfPresent(Int.self, forKey: .attempts) ?? 0
    }
}

struct ShareInboxItem: Identifiable, Equatable, Sendable {
    let id: String
    let folder: URL
    let audio: URL
    var info: ShareInboxInfo
}

/// Files shared into Parola wait here, in the App Group, until the app is open and can transcribe them.
enum ShareInbox {
    static let appGroupID = "group.app.parola.shared"
    static let folderName = "Inbox"
    static let infoFileName = ".parola-share.json"
    static let stagingSuffix = ".partial"

    static var defaultRoot: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent(folderName, isDirectory: true)
    }

    /// The folder only becomes an item when the copy and its JSON are both in place, so a crash never leaves a half item for the app to import.
    static func add(copying source: URL, named name: String? = nil, sourceApp: String? = nil, now: Date = Date(), root: URL) throws -> ShareInboxItem {
        let fm = FileManager.default
        let id = UUID().uuidString
        let staging = root.appendingPathComponent(id + stagingSuffix, isDirectory: true)
        let finalFolder = root.appendingPathComponent(id, isDirectory: true)
        let fileName = safeFileName(name ?? source.lastPathComponent)
        let info = ShareInboxInfo(sourceApp: sourceApp, date: now)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: staging.appendingPathComponent(fileName))
            try JSONEncoder().encode(info).write(to: staging.appendingPathComponent(infoFileName), options: .atomic)
            try fm.moveItem(at: staging, to: finalFolder)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        return ShareInboxItem(id: id, folder: finalFolder, audio: finalFolder.appendingPathComponent(fileName), info: info)
    }

    static func pending(root: URL) -> [ShareInboxItem] {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        let items = folders.compactMap { folder -> ShareInboxItem? in
            guard let found = item(at: folder) else {
                removeIfEmpty(folder)
                return nil
            }
            return found
        }
        return items.sorted { ($0.info.date, $0.id) < ($1.info.date, $1.id) }
    }

    static func remove(_ item: ShareInboxItem) {
        try? FileManager.default.removeItem(at: item.folder)
    }

    /// Nil when the new count could not be written, so a failing write can't hide a crashing item.
    static func beginAttempt(_ item: ShareInboxItem) -> ShareInboxItem? {
        adjustingAttempts(of: item, by: 1)
    }

    @discardableResult
    static func giveBackAttempt(_ item: ShareInboxItem) -> ShareInboxItem? {
        adjustingAttempts(of: item, by: -1)
    }

    private static func adjustingAttempts(of item: ShareInboxItem, by delta: Int) -> ShareInboxItem? {
        var updated = item
        updated.info.attempts = max(0, item.info.attempts + delta)
        guard let data = try? JSONEncoder().encode(updated.info),
              (try? data.write(to: item.folder.appendingPathComponent(infoFileName), options: .atomic)) != nil
        else { return nil }
        return updated
    }

    static func removeStaleStaging(root: URL, olderThan age: TimeInterval = 24 * 3600, now: Date = Date()) {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: []
        ) else { return }
        for folder in folders where folder.lastPathComponent.hasSuffix(stagingSuffix) {
            let modified = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, now.timeIntervalSince(modified) > age { try? fm.removeItem(at: folder) }
        }
    }

    private static func removeIfEmpty(_ folder: URL) {
        let fm = FileManager.default
        guard !folder.lastPathComponent.hasSuffix(stagingSuffix),
              let files = try? fm.contentsOfDirectory(atPath: folder.path),
              files.allSatisfy({ $0 == infoFileName }) else { return }
        try? fm.removeItem(at: folder)
    }

    private static func item(at folder: URL) -> ShareInboxItem? {
        guard !folder.lastPathComponent.hasSuffix(stagingSuffix) else { return nil }
        let fm = FileManager.default
        let infoURL = folder.appendingPathComponent(infoFileName)
        guard let data = try? Data(contentsOf: infoURL),
              let info = try? JSONDecoder().decode(ShareInboxInfo.self, from: data),
              let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [])
        else { return nil }
        guard let audio = files.first(where: { $0.lastPathComponent != infoFileName }) else { return nil }
        return ShareInboxItem(id: folder.lastPathComponent, folder: folder, audio: audio, info: info)
    }

    private static func safeFileName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty || cleaned == infoFileName ? "Audio" : cleaned
    }
}

/// What the share sheet takes: the file types the app transcribes. The extension lists are those of `FolderWatcher` in ParolaCore that iOS can read; anything else must be a type AVFoundation opens.
enum ShareInboxFormats {
    static let audioExtensions: Set<String> = ["mp3", "wav", "m4a", "aac", "flac", "aif", "aiff", "caf", "opus", "ogg"]
    static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "webm"]

    private static let openableTypes: [UTType] = AVURLAsset.audiovisualTypes().compactMap { UTType($0.rawValue) }

    static func accepts(fileName: String) -> Bool {
        let ext = (fileName as NSString).pathExtension.lowercased()
        if audioExtensions.contains(ext) || videoExtensions.contains(ext) { return true }
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext), !type.isDynamic else { return false }
        return type.conforms(to: .audiovisualContent) && openableTypes.contains { type.conforms(to: $0) }
    }

    static func lengthSeconds(of url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 else { return nil }
        return Double(file.length) / file.processingFormat.sampleRate
    }
}
