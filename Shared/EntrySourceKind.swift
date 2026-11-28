import Foundation
import ParolaCore

/// What a row's badge says an entry is: its category, or for a transcription what it was made from.
enum EntrySourceKind: Equatable {
    case meeting
    case dictation
    case audio
    case video
    case web

    init(entry: LibraryEntry) {
        switch entry.category {
        case .meeting: self = .meeting
        case .dictation: self = .dictation
        case .transcription:
            switch entry.manifest.source {
            case .web: self = .web
            case .microphone, .systemAudio: self = .audio
            case .file: self.init(fileName: entry.manifest.originalAudioName)
            }
        }
    }

    init(fileName: String) {
        self.init(url: URL(fileURLWithPath: fileName))
    }

    /// Intake's own audio/video table answers this; a row must not grow a second one.
    init(url: URL) {
        self = BatchMediaKind(url: url) == .video ? .video : .audio
    }
}
