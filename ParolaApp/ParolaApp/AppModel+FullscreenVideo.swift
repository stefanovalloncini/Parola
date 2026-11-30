import Foundation

extension AppModel {
    var canEnterFullscreenVideo: Bool { player != nil && hasVideo && !fullscreenVideo.isShown }

    func enterFullscreenVideo(_ presentation: FullscreenVideo.Presentation = .fullScreen) {
        guard canEnterFullscreenVideo else { return }
        fullscreenVideo.enter(model: self, presentation: presentation)
    }

    func exitFullscreenVideo() {
        fullscreenVideo.exit()
    }
}
