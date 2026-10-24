import AppKit

/// The system sounds dictation can play: one as a take starts, one as its text goes in, one when it can't go on.
enum DictationSound: Sendable {
    case start
    case finish
    case failure

    var systemName: NSSound.Name {
        switch self {
        case .start: "Tink"
        case .finish: "Pop"
        case .failure: "Basso"
        }
    }
}
