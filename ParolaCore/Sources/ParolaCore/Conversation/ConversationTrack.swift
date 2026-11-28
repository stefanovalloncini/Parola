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

        public var description: String {
            switch self {
            case .tooFew: "A conversation needs at least \(ConversationTracks.allowed.lowerBound) tracks."
            case .tooMany: "A conversation takes at most \(ConversationTracks.allowed.upperBound) tracks."
            case .unnamed: "Every track needs a speaker name."
            case .sameName(let name): "Two tracks are both named \(name)."
            }
        }

        public var errorDescription: String? { description }
    }

    /// The first thing that stops the tracks from running, or nil when they can.
    public static func problem(in tracks: [ConversationTrack]) -> Problem? {
        if tracks.count < allowed.lowerBound { return .tooFew }
        if tracks.count > allowed.upperBound { return .tooMany }
        var seen = Set<String>()
        for track in tracks {
            let name = track.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return .unnamed }
            guard seen.insert(name.lowercased()).inserted else { return .sameName(name) }
        }
        return nil
    }

    /// The name of the folder every file sits in, or the first file's name when they sit in more than one.
    public static func title(for urls: [URL]) -> String {
        guard let first = urls.first else { return "" }
        let folders = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        let folder = first.deletingLastPathComponent().lastPathComponent
        if folders.count == 1, !folder.isEmpty, folder != "/" { return folder }
        return first.deletingPathExtension().lastPathComponent
    }
}

/// A conversation track that could not be read or transcribed; the run stops there and keeps nothing.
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
