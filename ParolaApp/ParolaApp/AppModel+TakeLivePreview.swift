import Foundation
import ParolaCore

extension AppModel {
    /// The Parakeet model a mic take previews its words on beside its capture, or nil; a Whisper take streams through its own session.
    func micTakePreviewModel(savesAudioOnly: Bool) -> String? {
        let model = settings.selectedModel
        guard settings.useStreaming, !savesAudioOnly, ModelCatalog.canPreviewTake(id: model, language: settings.selectedLanguage),
              liveTextUnavailableReason(for: model) == nil else { return nil }
        return model
    }

    func predictsLivePreview(_ source: RecordSource, savesAudioOnly: Bool) -> Bool {
        source == .microphone && micTakePreviewModel(savesAudioOnly: savesAudioOnly) != nil
    }

    /// Before the mic capture starts: a take that previews gets a feed on the capture's tee.
    func prepareTakePreview(on source: any LiveAudioSource, take: TakeContext) async {
        cancelLiveMeeting()
        if liveMeeting?.isStopping == true { liveMeeting = nil }
        guard let model = micTakePreviewModel(savesAudioOnly: take.savesAudioOnly) else {
            updateSession(of: take.id) { $0.livePreview = false }
            return
        }
        let live = LiveMeetingTake(takeID: take.id, feed: LiveTakeFeed(), model: model, meLabel: "", landsLive: false)
        liveMeeting = live
        await source.setTee(live.feed.mic)
    }
}
