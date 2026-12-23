import Foundation
import ParolaCore

/// The app has a Library results view of its own, so Core's type is named through this.
typealias CoreSearchResults = ParolaCore.LibrarySearchResults

enum PaletteGroup: Int, CaseIterable, Hashable {
    case completions, recentSearches, recentRecordings, someWords, recordings, transcripts, people, folders, labels, commands, results

    var title: String {
        switch self {
        case .completions: String(localized: "Suggestions")
        case .recentSearches: String(localized: "Recent searches")
        case .recentRecordings: String(localized: "Recent recordings")
        case .someWords: String(localized: "Some of your words")
        case .recordings: String(localized: "Recordings")
        case .transcripts: String(localized: "In transcripts")
        case .people: String(localized: "People")
        case .folders: String(localized: "Folders")
        case .labels: String(localized: "Labels")
        case .commands: String(localized: "Commands")
        case .results: String(localized: "Results page")
        }
    }

    var canNarrow: Bool {
        switch self {
        case .recordings, .transcripts, .people, .folders, .labels, .commands, .someWords: true
        case .completions, .recentSearches, .recentRecordings, .results: false
        }
    }
}

enum PaletteOpening: Equatable {
    case here, newWindow, reveal
}

/// What a result row stands for, handed to the backend when it is opened.
enum PaletteTarget: Equatable {
    case recording(String)
    case hit(String, LibrarySearchHit)
    case exportRecording(String)
    case person(String)
    case folder(String)
    case label(String)
    case allResults(String)

    var honorsOpening: Bool {
        switch self {
        case .recording, .hit: true
        case .exportRecording, .person, .folder, .label, .allResults: false
        }
    }
}

enum PaletteAction: Equatable {
    case open(PaletteTarget, forcing: PaletteOpening? = nil)
    case command(String)
    case refill(String)
    case clearRecents
    case complete(LibrarySearchQuery.Token)
}

struct PaletteRow: Identifiable, Equatable {
    enum Kind: Equatable {
        case recent, recording, hit, person, folder, label, command, setting, completion, results, clear

        var spokenName: String {
            switch self {
            case .recent: String(localized: "Recent search")
            case .recording: String(localized: "Recording")
            case .hit: String(localized: "Match in transcript")
            case .person: String(localized: "Person")
            case .folder: String(localized: "Folder")
            case .label: String(localized: "Label")
            case .command: String(localized: "Command")
            case .setting: String(localized: "Setting")
            case .completion: String(localized: "Suggestion")
            case .results: String(localized: "Results page")
            case .clear: String(localized: "Command")
            }
        }
    }

    let id: String
    let kind: Kind
    let group: PaletteGroup
    var title: String
    var highlights: [Range<Int>] = []
    var subtitle: String?
    var trailing: String?
    var shortcut: [String] = []
    var symbol: String
    var isEnabled = true

    var spokenLabel: String {
        [kind.spokenName, title, subtitle, trailing].compactMap { $0 }.joined(separator: ", ")
    }
    let action: PaletteAction

    /// The label the row stands for, which draws its dot in place of the symbol.
    var label: String? {
        switch action {
        case .open(.label(let name), _): name
        case .complete(let token) where token.kind == .label: token.value
        default: nil
        }
    }
}

struct PaletteSection: Identifiable, Equatable {
    let group: PaletteGroup
    var rows: [PaletteRow]
    var countLabel: String?
    var hasMore = false
    var id: Int { group.rawValue }
}

struct PaletteStripItem: Identifiable, Equatable {
    let group: PaletteGroup?
    let title: String
    let count: Int
    var id: Int { group?.rawValue ?? -1 }
}

struct PaletteEntryInfo: Equatable {
    let id: String
    let title: String
    let meta: String
    var symbol = EntrySourceKind.audio.symbol
}

/// `LibrarySearchResults`, cut down to what the palette reads, so a test can hand it a stub.
struct PaletteAnswer: Equatable {
    var entries: [CoreSearchResults.Entry] = []
    var isPartial = false
    var hasText = true
    var recordingCount = 0
    var titleMatchCount = 0
    var transcriptHitCount = 0
    var hitsAreExact = true
    var people: [LibrarySearchSuggestion] = []
    var folders: [LibrarySearchSuggestion] = []
    var labels: [LibrarySearchSuggestion] = []

    init() {}

    init(_ results: CoreSearchResults) {
        entries = results.entries
        isPartial = results.isPartial
        hasText = results.query.hasText
        recordingCount = results.counts.recordings
        titleMatchCount = results.counts.titleMatches
        transcriptHitCount = results.counts.transcriptHits
        hitsAreExact = results.counts.hitsAreExact
        people = results.people
        folders = results.folders
        labels = results.labels
    }
}

enum PaletteKey: Equatable {
    case up, down, tab, backtab, escape, deleteBackward
    case open(PaletteOpening)
}

@MainActor
protocol PaletteBackend: AnyObject {
    func answer(for query: String) async -> PaletteAnswer
    func completions(forToken token: String, prefix: String) async -> [LibrarySearchSuggestion]
    func entryInfo(_ id: String) -> PaletteEntryInfo?
    func recentEntries(limit: Int) -> [PaletteEntryInfo]
    func commands() -> [AppCommand]
    func open(_ target: PaletteTarget, how: PaletteOpening, query: String)
}
