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

    /// Recording ▸ Show Live Transcript, the facts line, the pill's expand button and the status item all come here. Asked for where an unpinned panel can't be seen, as over a full-screen app, it is pinned for this take.
    func showLiveTranscript() {
        guard liveTranscriptTakeIsOn else { return }
        if !liveTranscriptPinned, !liveTranscriptOnActiveSpace() { liveTranscriptTakePin = recording?.takeID }
        settings.liveTranscriptPanelClosed = false
        liveTranscriptOpenedByHand = true
    }

    func toggleLiveTranscript() {
        if liveTranscriptPanelShown { closeLiveTranscript() } else { showLiveTranscript() }
    }

    /// Keep on Top, or the pin this take got when its panel was opened.
    var liveTranscriptPinned: Bool {
        settings.liveTranscriptKeepOnTop || (liveTranscriptTakePin != nil && liveTranscriptTakePin == recording?.takeID)
    }

    /// The pin button: unpinning drops this take's pin and Keep on Top together.
    func toggleLiveTranscriptPin() {
        if liveTranscriptPinned {
            liveTranscriptTakePin = nil
            if settings.liveTranscriptKeepOnTop { settings.liveTranscriptKeepOnTop = false }
        } else {
            settings.liveTranscriptKeepOnTop = true
        }
    }

    /// A take that landed while its panel was up: the panel stays and says where the take went, until that notice goes.
    var liveTranscriptShowsSaved: Bool {
        !liveTranscriptTakeIsOn && liveTranscriptPanelShown && takeSavedNotice != nil
    }

    /// The close button and Hide Live Transcript: the pill takes over, and the next take remembers it.
    func closeLiveTranscript() {
        liveTranscriptOpenedByHand = false
        settings.liveTranscriptPanelClosed = true
    }

    var recordingPillHiddenForTake: Bool {
        guard let take = recording else { return false }
        return take.takeID == recordingPillHiddenTake
    }

    func hideRecordingPillForTake() {
        recordingPillHiddenTake = recording?.takeID
    }

    func showRecordingPillAgain() {
        recordingPillHiddenTake = nil
    }

    /// What Copy All puts on the pasteboard: each turn with its speaker's name in front.
    func liveTranscriptPlainText() -> String {
        LiveParagraphs.make(from: liveSegments)
            .map { paragraph in [paragraph.speaker, paragraph.text].compactMap { $0 }.joined(separator: ": ") }
            .joined(separator: "\n\n")
    }
}
