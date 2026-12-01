import AVFoundation
import Foundation

/// One loaded recording the History plays: started once, stopped at most once.
@MainActor
protocol DictationClip: AnyObject {
    var onFinish: (@MainActor () -> Void)? { get set }
    func play() -> Bool
    func stop()
}

/// Plays one dictation's audio at a time for the History. It never publishes to Now Playing, so the media keys stay with the transcripts and Read Aloud.
@MainActor
@Observable
final class DictationAudioPlayer {
    private(set) var playingID: UUID?
    @ObservationIgnored var makeClip: @MainActor (URL) throws -> any DictationClip
    @ObservationIgnored private var clip: (any DictationClip)?

    init(makeClip: @escaping @MainActor (URL) throws -> any DictationClip) {
        self.makeClip = makeClip
    }

    /// Plays on the Mac's output only for a normal launch outside tests; a sandbox and a test play nothing.
    static func clipMaker(for bootstrap: AppBootstrap) -> @MainActor (URL) throws -> any DictationClip {
        let underTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        guard bootstrap.mode == .normal, bootstrap.sideEffects.contains(.readAloudSystem), !underTest else {
            return { _ in SilentDictationClip() }
        }
        return { try SpeakerDictationClip(url: $0) }
    }

    @discardableResult
    func play(_ id: UUID, url: URL) -> Bool {
        stop()
        guard let next = try? makeClip(url) else { return false }
        next.onFinish = { [weak self, weak next] in
            guard let self, let next, self.clip === next else { return }
            self.clip = nil
            self.playingID = nil
        }
        guard next.play() else { return false }
        clip = next
        playingID = id
        return true
    }

    func stop() {
        guard let current = clip else { return }
        clip = nil
        playingID = nil
        current.stop()
    }

    /// Read Aloud's handle on the clip: anything that pauses the players ends it.
    var handle: PlayerHandle {
        PlayerHandle(
            id: ObjectIdentifier(self),
            isPlaying: { [weak self] in self?.playingID != nil },
            pause: { [weak self] in self?.stop() },
            resume: {}
        )
    }
}

private final class SilentDictationClip: DictationClip {
    var onFinish: (@MainActor () -> Void)?
    func play() -> Bool { true }
    func stop() {}
}

private final class SpeakerDictationClip: DictationClip {
    var onFinish: (@MainActor () -> Void)?
    private let player: AVAudioPlayer
    private let listener = ClipFinishListener()

    init(url: URL) throws {
        player = try AVAudioPlayer(contentsOf: url)
        player.delegate = listener
        listener.onFinish = { [weak self] in self?.onFinish?() }
    }

    func play() -> Bool {
        player.prepareToPlay()
        return player.play()
    }

    func stop() {
        player.stop()
    }
}

private final class ClipFinishListener: NSObject, AVAudioPlayerDelegate {
    var onFinish: (@MainActor @Sendable () -> Void)?

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard let onFinish else { return }
        Task { @MainActor in onFinish() }
    }
}
