import Foundation
import ParolaCore

extension AppModel {
    /// A take with live text is running, so the panel has something to show.
    var liveTranscriptTakeIsOn: Bool {
        guard let take = recording, take.hasLiveText else { return false }
        switch take.state {
        case .recording, .paused, .finishing: return true
        default: return false
        }
    }

    /// Recording ▸ Show Live Transcript, the facts line, the pill's expand button and the status item all come here.
    func showLiveTranscript() {
        guard liveTranscriptTakeIsOn else { return }
        liveTranscriptPanelClosed = false
        liveTranscriptOpenedByHand = true
    }

    /// The close button and Hide Live Transcript: the pill takes over, and the next take remembers it.
    func closeLiveTranscript() {
        liveTranscriptOpenedByHand = false
        liveTranscriptPanelClosed = true
    }

    /// What Copy All puts on the pasteboard: each turn with its speaker's name in front.
    func liveTranscriptPlainText() -> String {
        LiveParagraphs.make(from: liveSegments)
            .map { paragraph in [paragraph.speaker, paragraph.text].compactMap { $0 }.joined(separator: ": ") }
            .joined(separator: "\n\n")
    }
}
