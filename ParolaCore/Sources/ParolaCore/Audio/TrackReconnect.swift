import Foundation

/// What a capture's track was built on: the device it hears through and the format it comes in. A change that leaves all
/// three as they were needs no reconnect.
struct TrackSignature: Equatable, Sendable {
    var device: UInt32?
    var sampleRate: Double
    var channels: UInt32
}

/// The one place that decides when a running track is brought back, and brings it back with its source's own restart, one
/// at a time. Listeners and the watchdog only poke it: a poke settles, then reconnects only when the device or format moved
/// from what the track was built on, or the audio system restarted under it; no buffer for `stallAfter` reconnects at once,
/// waiting longer after each stall until the track sends steadily again. Reconnects that bring no buffer back stop at
/// `attempts` until one comes or a listener pokes. Nothing starts after `stop()`.
actor TrackReconnect {
    enum Poke: Sendable {
        /// Something about the device or its format may have changed.
        case changed
        /// The audio system restarted, and every object the track was built on is gone.
        case restarted
    }

    enum Cause: String, LogSafe {
        case changed, restarted, stalled

        var logToken: String { rawValue }
    }

    struct Watch: Sendable {
        var clock: any Clock<Duration>
        /// How often the watchdog looks at the track's buffer count.
        var tick: Duration = .milliseconds(500)
        /// How long with no buffer counts as a stall: at first, then after each stall reconnect, the last one repeating.
        var stallAfter: [Duration] = [.seconds(2), .seconds(5), .seconds(10)]
        /// Looks in a row with buffers before the track counts as sending steadily again, and its stall wait starts over.
        var steadyTicks = 20
        /// How long a poke waits for more of the same, as AirPods take a moment to switch.
        var settle: Duration = .milliseconds(500)
        var attempts = 3

        static var live: Watch { Watch(clock: ContinuousClock()) }

        func stallTicks(after stalls: Int) -> Int {
            guard !stallAfter.isEmpty else { return 1 }
            let wait = stallAfter[min(stalls, stallAfter.count - 1)]
            return max(1, Int((wait / tick).rounded(.up)))
        }
    }

    /// Why a track sent no buffer for the whole stall wait, from a source that can tell.
    enum Quiet: Sendable {
        /// Nothing plays, so there is nothing to send.
        case nothingPlays
        /// Something plays and none of it arrives.
        case stalled
        /// The last start or rebuild failed.
        case broken
    }

    private let watch: Watch
    private let pulse: TapPulse
    private let current: @Sendable () async -> TrackSignature?
    /// The source's own restart; the signature the track is built on afterwards, nil when it did not come back.
    private let reconnect: @Sendable (Cause) async -> TrackSignature?
    /// Asked once the stall wait has passed; without it, as for one app's tap, no buffer always means a stall.
    private let whyQuiet: (@Sendable () async -> Quiet)?
    /// Told when `attempts` reconnects failed outright, by a source that ends its capture then.
    private let gaveUp: (@Sendable () async -> Void)?
    private var builtOn: TrackSignature?
    private var lastBeats = 0
    private var quietTicks = 0
    private var flowingTicks = 0
    private var stalls = 0
    private var fruitless = 0
    private var stopped = false
    private var reconnecting = false
    private var settlingKind: Poke?
    private var pokedMeanwhile: Poke?
    private var watching: Task<Void, Never>?
    private var settling: Task<Void, Never>?

    init(
        watch: Watch, pulse: TapPulse, current: @escaping @Sendable () async -> TrackSignature?,
        whyQuiet: (@Sendable () async -> Quiet)? = nil, gaveUp: (@Sendable () async -> Void)? = nil,
        reconnect: @escaping @Sendable (Cause) async -> TrackSignature?
    ) {
        self.watch = watch
        self.pulse = pulse
        self.current = current
        self.reconnect = reconnect
        self.whyQuiet = whyQuiet
        self.gaveUp = gaveUp
    }

    func start(builtOn signature: TrackSignature?) {
        guard !stopped, watching == nil else { return }
        builtOn = signature
        lastBeats = pulse.beats
        let watch = watch
        watching = Task { [weak self] in
            while !Task.isCancelled {
                guard (try? await watch.clock.sleep(for: watch.tick)) != nil else { return }
                guard let self, await self.look() else { return }
            }
        }
    }

    func poke(_ kind: Poke) {
        guard !stopped else { return }
        guard !reconnecting else {
            pokedMeanwhile = Self.stronger(pokedMeanwhile, kind)
            return
        }
        settlingKind = Self.stronger(settlingKind, kind)
        settling?.cancel()
        let watch = watch
        settling = Task { [weak self] in
            guard (try? await watch.clock.sleep(for: watch.settle)) != nil else { return }
            await self?.settled()
        }
    }

    /// The source stops itself: a reconnect still under way finds it stopped there, and this one starts nothing more.
    func stop() {
        stopped = true
        watching?.cancel()
        watching = nil
        settling?.cancel()
        settling = nil
        settlingKind = nil
        pokedMeanwhile = nil
    }

    /// The source built the track again by itself, as when it follows the app's new processes: later pokes compare with this.
    func rebuilt(on signature: TrackSignature?) {
        guard !stopped, let signature else { return }
        builtOn = signature
        quietTicks = 0
        lastBeats = pulse.beats
    }

    private static func stronger(_ held: Poke?, _ new: Poke) -> Poke {
        held == .restarted ? .restarted : new
    }

    private func settled() async {
        guard let kind = settlingKind else { return }
        settling = nil
        settlingKind = nil
        guard !stopped, !reconnecting else { return }
        if kind == .restarted {
            await bringBack(.restarted)
            return
        }
        let now = await current()
        guard !stopped else { return }
        guard now == nil || now != builtOn else {
            ParolaLog.notice(.audioCapture, "a track's device changed nothing it was built on")
            return
        }
        await bringBack(.changed)
    }

    /// One look at the track. A buffer since the last look clears the counts; none for the stall wait reconnects.
    private func look() async -> Bool {
        guard !stopped else { return false }
        let beats = pulse.beats
        guard beats == lastBeats else {
            lastBeats = beats
            quietTicks = 0
            fruitless = 0
            flowingTicks += 1
            if flowingTicks >= watch.steadyTicks { stalls = 0 }
            return true
        }
        flowingTicks = 0
        guard !reconnecting, settling == nil else {
            quietTicks = 0
            return true
        }
        quietTicks += 1
        guard quietTicks >= watch.stallTicks(after: stalls) else { return true }
        quietTicks = 0
        if let whyQuiet, await !needsReconnect(whyQuiet) { return !stopped }
        guard fruitless < watch.attempts else { return true }
        stalls += 1
        ParolaLog.notice(.audioCapture, "a track stopped sending buffers", [.attempt: .int(stalls)])
        await bringBack(.stalled)
        return true
    }

    private func needsReconnect(_ whyQuiet: @Sendable () async -> Quiet) async -> Bool {
        let why = await whyQuiet()
        guard !stopped, !reconnecting, settling == nil, pulse.beats == lastBeats else { return false }
        switch why {
        case .nothingPlays:
            fruitless = 0
            stalls = 0
            return false
        case .broken where fruitless >= watch.attempts:
            if let gaveUp { await gaveUp() }
            return false
        case .broken, .stalled:
            return true
        }
    }

    private func bringBack(_ cause: Cause) async {
        guard !stopped, !reconnecting else { return }
        reconnecting = true
        fruitless += 1
        ParolaLog.notice(.audioCapture, "reconnecting a track", [.stage: .safe(cause), .attempt: .int(fruitless)])
        let rebuilt = await reconnect(cause)
        reconnecting = false
        guard !stopped else { return }
        if let rebuilt {
            builtOn = rebuilt
        } else {
            ParolaLog.error(.audioCapture, "a track did not reconnect", [.stage: .safe(cause), .attempt: .int(fruitless)])
            if fruitless >= watch.attempts {
                ParolaLog.error(.audioCapture, "a track gave up reconnecting until it sends again or its device changes")
                if let gaveUp { await gaveUp() }
                guard !stopped else { return }
            }
        }
        quietTicks = 0
        lastBeats = pulse.beats
        if let kind = pokedMeanwhile {
            pokedMeanwhile = nil
            poke(kind)
        }
    }
}
