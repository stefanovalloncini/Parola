import Foundation

/// One speaker's file in a conversation recorded with a file per person.
public struct ConversationTrack: Codable, Hashable, Sendable {
    public var url: URL
    public var speaker: String

    public init(url: URL, speaker: String) {
        self.url = url
        self.speaker = speaker
    }

    /// The speaker a file starts with: its name without the extension.
    public init(url: URL) {
        self.init(url: url, speaker: url.deletingPathExtension().lastPathComponent)
    }
}

/// What a set of tracks has to be before it runs, and the title its transcript takes.
public enum ConversationTracks {
    public static let allowed = 2...8

    public enum Problem: Error, LocalizedError, Equatable, Sendable, CustomStringConvertible {
        case tooFew
        case tooMany
        case unnamed
        case sameName(String)
        case sameFile(String)

        public var description: String {
            switch self {
            case .tooFew: "A conversation needs at least \(ConversationTracks.allowed.lowerBound) tracks."
            case .tooMany: "A conversation takes at most \(ConversationTracks.allowed.upperBound) tracks."
            case .unnamed: "Every track needs a speaker name."
            case .sameName(let name): "Two tracks are both named \(name)."
            case .sameFile(let name): "The same file is in two tracks: \(name)."
            }
        }

        public var errorDescription: String? { description }
    }

    /// The first thing that stops the tracks from running, or nil when they can. Files are told apart by their paths as
    /// written; `files`, one per track from ``resolvedFiles(of:)``, tells them apart through their links too.
    public static func problem(in tracks: [ConversationTrack], files: [String]? = nil) -> Problem? {
        if tracks.count < allowed.lowerBound { return .tooFew }
        if tracks.count > allowed.upperBound { return .tooMany }
        let paths = files.flatMap { $0.count == tracks.count ? $0 : nil } ?? tracks.map(\.url.standardizedFileURL.path)
        var seen = Set<String>()
        for path in paths {
            guard seen.insert(path).inserted else { return .sameFile(URL(fileURLWithPath: path).lastPathComponent) }
        }
        var names = Set<String>()
        for track in tracks {
            let name = track.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return .unnamed }
            guard names.insert(name.lowercased()).inserted else { return .sameName(name) }
        }
        return nil
    }

    /// Each file's path through its links. It reads the disk, so it runs off the main thread and the Swift pool.
    public static func resolvedFiles(of urls: [URL]) -> [String] {
        urls.map(resolvedFile(of:))
    }

    static func resolvedFile(of url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// The folder every file sits in as the Finder names it, or the first file's name when they sit in more than one.
    /// It reads the disk, so it runs off the main thread and the Swift pool.
    public static func title(for urls: [URL]) -> String {
        guard let first = urls.first else { return "" }
        let folders = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        let folder = first.deletingLastPathComponent()
        if folders.count == 1, !folder.lastPathComponent.isEmpty, folder.path != "/" {
            return FileManager.default.displayName(atPath: folder.path)
        }
        return first.deletingPathExtension().lastPathComponent.replacingOccurrences(of: ":", with: "/")
    }
}

/// A conversation track whose file could not be read; the run stops there and keeps nothing.
public struct ConversationTrackFailure: Error, LocalizedError, CustomStringConvertible {
    public let track: ConversationTrack
    public let underlying: any Error

    public init(track: ConversationTrack, underlying: any Error) {
        self.track = track
        self.underlying = underlying
    }

    public var description: String {
        "\(track.speaker)'s track (\(track.url.lastPathComponent)): \(String(describing: underlying))"
    }

    public var errorDescription: String? { description }
}
