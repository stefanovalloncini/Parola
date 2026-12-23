import Foundation
import ParolaCore

/// What the link sheet's field holds: the links in it, the videos of a playlist's address, and which of them Parola already has.
@MainActor
@Observable
final class LinkDraft {
    enum Listing: Equatable {
        case none
        case reading
        case read(LinkPlaylist)
        case failed(String)
    }

    /// Above this many links, Transcribe asks first.
    static let asksAbove = 20

    var text = "" {
        didSet {
            guard text != oldValue else { return }
            list = LinkList(text)
            readPlaylist()
            settle()
        }
    }
    private(set) var list = LinkList()
    private(set) var listing: Listing = .none {
        didSet { if listing != oldValue { settle() } }
    }
    var takesWholePlaylist = true {
        didSet { if takesWholePlaylist != oldValue { settle() } }
    }
    /// Everything Transcribe could take, in order.
    private(set) var videos: [LinkPlaylist.Video] = []
    /// Those of them Parola already has.
    private(set) var known: [LinkPlaylist.Video] = []
    @ObservationIgnored private var fresh: [LinkPlaylist.Video] = []
    /// Whether the links Parola already has run again; the setting for files it already has says where this starts.
    var repeatsKnown = false

    @ObservationIgnored private var knownPages: Set<String> = []
    @ObservationIgnored private var fetcher: (any LinkFetcher)?
    @ObservationIgnored private(set) var reading: Task<Void, Never>?

    func open(with links: [URL], fetcher: any LinkFetcher, knownPages: Set<String>, policy: DuplicateImportPolicy) {
        self.fetcher = fetcher
        self.knownPages = knownPages
        repeatsKnown = policy == .transcribeAgain
        if !links.isEmpty { text = links.map(\.absoluteString).joined(separator: "\n") }
    }

    func close() {
        reading?.cancel()
        reading = nil
    }

    // MARK: - What the field asks for

    /// The playlist's own page, when it is all the field holds.
    var playlistLink: URL? {
        list.links.count == 1 ? list.links.first(where: \.isYouTubePlaylist) : nil
    }

    /// The one link the sheet treats on its own, with its earlier transcript and its captions.
    var single: URL? { videos.count == 1 ? videos[0].url : nil }

    /// What Transcribe queues: the links Parola already has only if they are to run again.
    var chosen: [LinkPlaylist.Video] {
        let all = videos
        return repeatsKnown ? all : fresh
    }

    /// Worked out once for each change, not on every redraw: a playlist can hold thousands.
    private func settle() {
        if playlistLink == nil {
            videos = list.links.filter { !$0.isYouTubePlaylist && !$0.isYouTubeChannel }.map { LinkPlaylist.Video(url: $0) }
        } else if case .read(let playlist) = listing {
            videos = takesWholePlaylist ? playlist.videos : Array(playlist.videos.prefix(1))
        } else {
            videos = []
        }
        known = videos.filter(isKnown)
        fresh = videos.filter { !isKnown($0) }
    }

    var hasChannel: Bool { list.links.contains(where: \.isYouTubeChannel) }

    /// Playlists among other links, which the sheet can't ask about one by one.
    var hasPlaylistAmongLinks: Bool { playlistLink == nil && list.links.contains(where: \.isYouTubePlaylist) }

    private func isKnown(_ video: LinkPlaylist.Video) -> Bool {
        SourceLink.key(for: video.url).map(knownPages.contains) ?? false
    }

    // MARK: - The playlist

    /// Lists the playlist once the address has stood still for a moment, so typing one doesn't ask for each letter.
    func readPlaylist() {
        reading?.cancel()
        reading = nil
        guard let link = playlistLink, let fetcher else {
            listing = .none
            return
        }
        listing = .reading
        reading = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(400))
                let playlist = try await fetcher.listPlaylist(url: link)
                try Task.checkCancellation()
                self?.listing = .read(playlist)
            } catch {
                guard !Task.isCancelled else { return }
                self?.listing = .failed(FailureText.message(for: error))
            }
        }
    }
}
