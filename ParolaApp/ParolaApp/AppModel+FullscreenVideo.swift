import AppKit

extension AppModel {
    var canEnterFullscreenVideo: Bool { player != nil && hasVideo && !fullscreenVideo.isShown }

    /// Whether ⌃⌘F belongs to the video: not while the main window is itself full screen, where it is the way out.
    var fullscreenVideoOwnsKey: Bool {
        canEnterFullscreenVideo && !(mainWindow?.styleMask.contains(.fullScreen) ?? false)
    }

    func enterFullscreenVideo(_ presentation: FullscreenVideo.Presentation = .fullScreen) {
        if fullscreenVideo.isShown {
            fullscreenVideo.bringForward()
            return
        }
        guard canEnterFullscreenVideo else { return }
        fullscreenVideo.enter(model: self, presentation: presentation)
    }

    func exitFullscreenVideo() {
        fullscreenVideo.exit()
    }
}
