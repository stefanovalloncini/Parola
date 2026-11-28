import AVFoundation
import Foundation
import UniformTypeIdentifiers
import os

/// What intake makes of a file, from its name alone: watched folders, drops, Open With and the open panels ask for every entry, so nothing here reads a file.
public enum MediaFileKind: Sendable, Equatable {
    case media
    /// Audio or video by type, or a type macOS doesn't know, that nothing on this Mac opens (`.wma`, `.flv`, `.mka`).
    case unreadable
    /// A transport stream or TypeScript; `.m2ts` is the name that is safe to read as video.
    case ambiguousTransportStream
    case notMedia

    /// Raised when the rule takes in more files, so a baseline made under an older one can be told apart.
    public static let ruleRevision = 2

    public var isMedia: Bool { self == .media }

    public init(name: String) {
        guard let ext = Self.fileExtension(of: name) else {
            self = .notMedia
            return
        }
        self.init(extension: ext)
    }

    public init(url: URL) {
        self.init(name: url.lastPathComponent)
    }

    /// For a file a drag only promises: its declared type stands in for the name it will get.
    public init(typeIdentifier: String) {
        guard let ext = UTType(typeIdentifier)?.preferredFilenameExtension?.lowercased() else {
            self = .notMedia
            return
        }
        self.init(extension: ext)
    }

    private init(extension ext: String) {
        if let known = Self.verdicts.withLock({ $0[ext] }) {
            self = known
            return
        }
        let decided = Self.decide(ext)
        Self.verdicts.withLock { cache in
            if cache.count < Self.cacheLimit { cache[ext] = decided }
        }
        self = decided
    }

    /// Whether the name is on the lists intake took before this rule existed.
    public static func isOnFixedList(name: String) -> Bool {
        fileExtension(of: name).map(fixedList.contains) ?? false
    }

    /// Whether AVFoundation lists the file's type: false for `.mkv`, `.webm` and `.wmv`, which intake still takes.
    public static func isOpenableByMacOS(name: String) -> Bool {
        guard let ext = fileExtension(of: name), let type = UTType(filenameExtension: ext) else { return false }
        if type.isDynamic { return undeclaredOpenableExtensions.contains(ext) }
        return openableTypes.contains { type.conforms(to: $0) }
    }

    /// What an open panel offers: today's extensions plus every openable audiovisual type intake takes by name.
    public static let openPanelTypes: [UTType] = {
        var seen = Set<String>()
        var types: [UTType] = []
        let fixed = fixedList.sorted().compactMap { UTType(filenameExtension: $0) }
        let openable = openableTypes.filter { type in
            type.conforms(to: .audiovisualContent) && MediaFileKind(typeIdentifier: type.identifier).isMedia
        }
        let undeclared = undeclaredOpenableExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
        for type in fixed + openable + undeclared where seen.insert(type.identifier).inserted {
            types.append(type)
        }
        return types
    }()

    private static let fixedList = FolderWatcher.audioExtensions.union(FolderWatcher.videoExtensions)
    private static let longestExtension = 16
    private static let cacheLimit = 4096
    private static let verdicts = OSAllocatedUnfairLock<[String: MediaFileKind]>(initialState: [:])

    private static let openableTypes: [UTType] = AVURLAsset.audiovisualTypes().compactMap { UTType($0.rawValue) }

    /// AVFoundation opens some kinds macOS declares no type for (`.vob`, `.awb`, `.mpa`); their names come from its own list, less the caption formats.
    private static let undeclaredOpenableExtensions: Set<String> = Set(
        openableTypes.filter(\.isDynamic).flatMap { $0.tags[.filenameExtension] ?? [] }.map { $0.lowercased() }
    ).subtracting(["itt", "sc2", "scc", "ttml", "vtt", "webvtt"])

    private static func fileExtension(of name: String) -> String? {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return nil }
        let ext = name[name.index(after: dot)...]
        guard !ext.isEmpty, ext.count <= longestExtension else { return nil }
        return ext.lowercased()
    }

    private static func decide(_ ext: String) -> MediaFileKind {
        if fixedList.contains(ext) { return .media }
        // TypeScript shares .ts, and whether this Mac knows that depends on whether Xcode is installed.
        if ext == "ts" { return .ambiguousTransportStream }
        guard let type = UTType(filenameExtension: ext) else { return .notMedia }
        if type.isDynamic { return undeclaredOpenableExtensions.contains(ext) ? .media : .unreadable }
        guard type.conforms(to: .audiovisualContent) else { return .notMedia }
        return openableTypes.contains { type.conforms(to: $0) } ? .media : .unreadable
    }
}
