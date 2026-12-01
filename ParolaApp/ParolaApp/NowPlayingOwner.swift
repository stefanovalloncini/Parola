import MediaPlayer
import ParolaSpeech

/// The system's play and skip commands and Now Playing, shared by Read Aloud and every transcript player.
@MainActor
final class NowPlayingOwner {
    let system: any NowPlayingPublishing
    private var lanes: [Weak] = []
    private weak var holder: NowPlayingLane?
    private var plays = 0

    private struct Weak {
        weak var lane: NowPlayingLane?
    }

    init(system: any NowPlayingPublishing) {
        self.system = system
        system.onCommand = { [weak self] command in
            self?.holder?.onCommand?(command) ?? .noActionableNowPlayingItem
        }
    }

    func lane() -> NowPlayingLane {
        let lane = NowPlayingLane(owner: self)
        lanes.removeAll { $0.lane == nil }
        lanes.append(Weak(lane: lane))
        return lane
    }

    fileprivate func published(by lane: NowPlayingLane, isPlaying: Bool) {
        lane.isPlaying = isPlaying
        if isPlaying {
            plays += 1
            lane.lastPlay = plays
        }
        guard isPlaying || holder == nil || holder === lane else { return }
        holder = lane
        lane.shown?(system)
    }

    fileprivate func withdrawn(by lane: NowPlayingLane) {
        guard holder === lane else { return }
        let next = lanes.compactMap(\.lane)
            .filter { $0 !== lane && $0.shown != nil && $0.isPlaying }
            .max { $0.lastPlay < $1.lastPlay }
        holder = next
        if let next { next.shown?(system) } else { system.withdraw() }
    }
}

/// One player's way to the shared Now Playing: it publishes and withdraws as if it were alone.
@MainActor
final class NowPlayingLane: NowPlayingPublishing {
    var onCommand: ((NowPlayingCommand) -> MPRemoteCommandHandlerStatus)?
    fileprivate var shown: ((any NowPlayingPublishing) -> Void)?
    fileprivate var lastPlay = 0
    /// A paused lane never takes over from one that lets go: a reader yielding to a take hands the keys back to the system.
    fileprivate var isPlaying = false
    private weak var owner: NowPlayingOwner?

    fileprivate init(owner: NowPlayingOwner) {
        self.owner = owner
    }

    func publish(title: String, unitIndex: Int, unitCount: Int, isPlaying: Bool) {
        shown = { $0.publish(title: title, unitIndex: unitIndex, unitCount: unitCount, isPlaying: isPlaying) }
        owner?.published(by: self, isPlaying: isPlaying)
    }

    func publish(title: String, clock: NowPlayingClock, isPlaying: Bool) {
        shown = { $0.publish(title: title, clock: clock, isPlaying: isPlaying) }
        owner?.published(by: self, isPlaying: isPlaying)
    }

    func withdraw() {
        guard shown != nil else { return }
        shown = nil
        isPlaying = false
        owner?.withdrawn(by: self)
    }
}
