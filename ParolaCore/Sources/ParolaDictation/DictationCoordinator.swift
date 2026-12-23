import Foundation
import os
import ParolaCore

public actor DictationCoordinator {
    public enum State: Sendable, Equatable {
        case idle
        case listening
        case transcribing
        case failed(String)
    }

    public private(set) var state: State = .idle
    public private(set) var mode: DictationMode

    private static let signposter = OSSignposter(subsystem: "app.parola.core", category: "dictation")

    private let hotkey: any HotkeyMonitor
    private let recorder: any DictationRecorder
    private let inserter: any TextInserter
    private let postProcessor: any TextPostProcessor
    private let onStateChange: @Sendable (State) async -> Void
    private let mediaSession: MediaSession?
    private let mediaConfigProvider: (@Sendable () async -> MediaSessionConfig)?
    private var configurationProvider: (@Sendable () async -> DictationPipelineConfiguration)?
    private var targetProvider: (@Sendable (DictationPipelineConfiguration) async -> DictationTarget?)?
    private var willListen: (@Sendable () async -> Void)?
    private let onTakeFinished: (@Sendable (DictationTakeReport) async -> Void)?
    private var captureBegan: ContinuousClock.Instant?
    /// Begun at the press, ended once the take's text is inserted or the take ends without it; it rides on the take's job.
    private var pressToInsert: OSSignpostIntervalState?
    private var eventTask: Task<Void, Never>?
    private var eventContinuation: AsyncStream<(HotkeyEvent, Date)>.Continuation?

    private var pressStartedAt: Date?
    private var hybridLocked: Bool = false
    private static let hybridHoldThreshold: TimeInterval = 0.3

    /// Bumped by every transition that leaves (or gives up) the listening state. `beginListening`
    /// captures it before its awaits and rolls back its own setup if a teardown raced it — the
    /// actor is reentrant, so a stop/abort can run while `recorder.start()` is still suspended.
    private var generation: UInt64 = 0

    /// The generation of the take the latest press began; nil when that press began none. A `.cancel` withdraws a take only while this is still the live generation.
    private var pressOwner: UInt64?

    /// True while `beginListening` is awaiting `recorder.start()`. The actor is reentrant, so a
    /// release can land before the recorder is up; we defer it and replay it once `.listening` is
    /// real, so `.listening` never reports a session that can't yet be stopped-and-transcribed.
    private var startInFlight = false
    private var releaseDuringStart = false
    private var releaseDuringStartAt: Date?
    private var stopRequestedDuringStart = false
    /// The next take to finish keeps its text out of the focused field: the Mac is locking or going to sleep.
    private var holdsNextTake = false

    /// Set before the teardown awaits: an event that enters `handle` while stop/abort is
    /// suspended would otherwise pass the state guard, bump the generation itself, and
    /// revive a live recorder nobody owns anymore (hot mic, stuck HUD).
    private var shutDown = false

    private struct Job {
        let settle: AsyncStream<Void>.Continuation
        var take: DictationTake?
        var finalizing: Task<String, any Error>?
        /// Why the take ended by itself, when it did; its line shows once what was heard has landed.
        var endedBecause: String?
        var pressToInsert: OSSignpostIntervalState?
        var holdsText = false
        var handsOver = false
    }

    private enum TakeBinding: Sendable {
        case insertion(DictationTakeBinding)
        case handover(DictationHandover)
    }

    /// The reason the take being finished now ended by itself.
    private var endedBecause: String?

    /// The start under way is downloading its model, so a key let go meanwhile spoke to no microphone.
    private var startWaitsForModel = false

    /// True from the moment a capture ends until the recorder is free and the state is published; a press in between is replayed after.
    private var endInFlight = false
    private var endToken: UInt64 = 0
    private var deferredEvents: [(event: HotkeyEvent, at: Date)] = []

    private var isListening = false
    private var resting: State = .idle
    private var processing = 0
    private var captureConfiguration: DictationPipelineConfiguration?
    private var jobs: [UInt64: Job] = [:]
    private var lastSettled: AsyncStream<Void>?
    private var completions: [UInt64: Task<Void, Never>] = [:]
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []

    private var finishes: UInt64 = 0

    private let features: FeatureSet

    public init(
        hotkey: any HotkeyMonitor,
        recorder: any DictationRecorder,
        inserter: any TextInserter,
        postProcessor: (any TextPostProcessor)? = nil,
        mode: DictationMode = .pushToTalk,
        mediaSession: MediaSession? = nil,
        mediaConfigProvider: (@Sendable () async -> MediaSessionConfig)? = nil,
        configurationProvider: (@Sendable () async -> DictationPipelineConfiguration)? = nil,
        targetProvider: (@Sendable (DictationPipelineConfiguration) async -> DictationTarget?)? = nil,
        willListen: (@Sendable () async -> Void)? = nil,
        onTakeFinished: (@Sendable (DictationTakeReport) async -> Void)? = nil,
        features: FeatureSet = .resolve(),
        onStateChange: @escaping @Sendable (State) async -> Void
    ) {
        self.hotkey = hotkey
        self.recorder = recorder
        self.inserter = inserter
        self.postProcessor = postProcessor ?? PassThroughPostProcessor()
        self.mode = mode
        self.mediaSession = mediaSession
        self.mediaConfigProvider = mediaConfigProvider
        self.configurationProvider = configurationProvider
        self.targetProvider = targetProvider
        self.willListen = willListen
        self.onTakeFinished = onTakeFinished
        self.features = features
        self.onStateChange = onStateChange
    }

    public init(
        hotkey: any HotkeyMonitor,
        recorder: any DictationRecorder,
        inserter: any TextInserter,
        postProcessor: (any TextPostProcessor)? = nil,
        mode: DictationMode = .pushToTalk,
        mediaSession: MediaSession? = nil,
        mediaConfigProvider: (@Sendable () async -> MediaSessionConfig)? = nil,
        configurationProvider: (@Sendable () async -> DictationPipelineConfiguration)? = nil,
        targetProvider: (@Sendable (DictationPipelineConfiguration) async -> DictationTarget?)? = nil,
        willListen: (@Sendable () async -> Void)? = nil,
        onTakeFinished: (@Sendable (DictationTakeReport) async -> Void)? = nil,
        features: FeatureSet = .resolve()
    ) {
        self.hotkey = hotkey
        self.recorder = recorder
        self.inserter = inserter
        self.postProcessor = postProcessor ?? PassThroughPostProcessor()
        self.mode = mode
        self.mediaSession = mediaSession
        self.mediaConfigProvider = mediaConfigProvider
        self.configurationProvider = configurationProvider
        self.targetProvider = targetProvider
        self.willListen = willListen
        self.onTakeFinished = onTakeFinished
        self.features = features
        self.onStateChange = { _ in }
    }

    deinit {
        eventContinuation?.finish()
        eventTask?.cancel()
    }

    public func setMode(_ newMode: DictationMode) {
        mode = newMode
        hybridLocked = false
    }

    public func startMonitoring() async {
        guard features.isEnabled(.dictation) else { return }
        shutDown = false
        await hotkey.stop()
        eventTask?.cancel()
        eventContinuation?.finish()
        let (stream, continuation) = AsyncStream.makeStream(of: (HotkeyEvent, Date).self)
        eventContinuation = continuation
        eventTask = Task { [weak self] in
            for await (event, capturedAt) in stream {
                await self?.handle(event, capturedAt: capturedAt)
            }
        }
        // Events wait behind recorder start/stop awaits, so the time they carry is when the key moved, not when they are handled.
        await hotkey.startTimed { event, capturedAt in
            continuation.yield((event, capturedAt))
        }
    }

    /// Stops listening for hotkeys. If a recording is in flight, transcribes and inserts it
    /// so the user's last utterance isn't dropped. With `waitingForTakes`, it also waits for every earlier take to land;
    /// without it, they finish on their own, so a stuck take never holds up the next coordinator.
    /// Use ``abortMonitoring()`` for "give up" semantics that discard pending audio.
    public func stopMonitoring(waitingForTakes: Bool = true) async {
        shutDown = true
        generation &+= 1
        await teardownMonitor()
        if isListening {
            await finishListening()
        } else {
            resting = .idle
        }
        if waitingForTakes { await drain() }
        await publishState()
    }

    /// Stops listening and discards any in-flight recording and every take not yet inserted.
    public func abortMonitoring() async {
        shutDown = true
        generation &+= 1
        await teardownMonitor()
        if isListening {
            isListening = false
            captureConfiguration = nil
            await mediaSession?.exitRecording(holder: .dictation)
            await recorder.stopAndDiscard()
        } else if startInFlight {
            await recorder.stopAndDiscard()
        }
        await dropTakes(Array(jobs.keys))
        resting = .idle
        await publishState()
    }

    /// Drops every take that hands its words over, the one being recorded too: a quit leaves nobody to read what becomes of them.
    public func dropHandedOverTakes() async {
        if isListening, captureConfiguration?.handover != nil { await cancelListening() }
        await dropTakes(jobs.filter { $0.value.handsOver }.map(\.key))
        await publishState()
    }

    /// Drops the take being recorded and leaves the ones still being processed alone.
    public func cancelListening() async {
        guard isListening else {
            if startInFlight {
                generation &+= 1
                await announceDroppedStart()
                await recorder.stopAndDiscard()
                return
            }
            if endInFlight { deferredEvents = [] }
            return
        }
        generation &+= 1
        isListening = false
        captureConfiguration = nil
        hybridLocked = false
        let token = beginEnding()
        await publishState()
        await mediaSession?.exitRecording(holder: .dictation)
        await recorder.stopAndDiscard()
        await finishEnding(token)
    }

    /// Waits until every released take has been inserted, failed or dropped.
    public func drain() async {
        guard processing > 0 else { return }
        await withCheckedContinuation { drainWaiters.append($0) }
    }

    /// Test seam: waits for every take's processing task to run to its end, including takes already dropped.
    func finishedProcessing() async {
        while let task = completions.values.first { await task.value }
    }

    private func beginEnding() -> UInt64 {
        endInFlight = true
        endToken &+= 1
        return endToken
    }

    private func finishEnding(_ token: UInt64) async {
        guard token == endToken, endInFlight else { return }
        endInFlight = false
        let replay = deferredEvents
        deferredEvents = []
        for (event, at) in replay { await handle(event, capturedAt: at) }
    }

    /// A release or a second tap that comes while its press is still held back cancels that press, so the mic never opens for a tap already over.
    private func deferEvent(_ event: HotkeyEvent, at capturedAt: Date) {
        let pendingPress: Bool = { if case .press? = deferredEvents.last?.event { true } else { false } }()
        switch (mode, event) {
        case (_, .cancel):
            if pendingPress { deferredEvents.removeLast() }
        case (.pushToTalk, .press):
            deferredEvents.append((event, capturedAt))
        case (.pushToTalk, .release):
            if pendingPress { deferredEvents.removeLast() }
        case (.toggle, .press):
            if pendingPress { deferredEvents.removeLast() } else { deferredEvents.append((event, capturedAt)) }
        case (.toggle, .release):
            break
        case (.hybrid, .press):
            if deferredEvents.count == 2, case .release = deferredEvents[1].event {
                deferredEvents = []
            } else if !pendingPress {
                deferredEvents.append((event, capturedAt))
            }
        case (.hybrid, .release):
            guard pendingPress, let pressedAt = deferredEvents.last?.at else { return }
            if capturedAt.timeIntervalSince(pressedAt) >= Self.hybridHoldThreshold {
                deferredEvents.removeLast()
            } else {
                deferredEvents.append((event, capturedAt))
            }
        }
    }

    private func teardownMonitor() async {
        await hotkey.stop()
        eventContinuation?.finish()
        eventContinuation = nil
        eventTask?.cancel()
        eventTask = nil
    }

    public func simulatePress() async { await handle(.press) }
    public func simulateRelease() async { await handle(.release) }

    /// Explicit stop for UI affordances (HUD button, menu bar, intents): finishes the
    /// session in every mode, unlike a `.release` event, which toggle mode ignores.
    public func stopListening() async {
        guard !shutDown else { return }
        if startInFlight {
            stopRequestedDuringStart = true
            return
        }
        if isListening {
            await finishListening()
        } else if processing == 0, case .failed = resting {
            resting = .idle
            await publishState()
        }
    }

    /// Ends the take being recorded as ``stopListening()`` does, but its text is only reported, never inserted. Takes already being processed are left alone.
    public func stopListeningWithoutInserting() async {
        guard !shutDown else { return }
        if startInFlight {
            stopRequestedDuringStart = true
            holdsNextTake = true
            return
        }
        guard isListening else { return }
        holdsNextTake = true
        await finishListening()
    }

    /// Gives up on the take being processed now, the oldest one: its late text is never inserted and queued takes still run.
    /// Returns false when none is running.
    @discardableResult
    public func abandonTranscription() async -> Bool {
        guard case .transcribing = state, let oldest = jobs.keys.min() else { return false }
        return await abandon(oldest)
    }

    /// Waits up to `limit` for the take being processed now, then gives that one up as
    /// ``abandonTranscription()`` does. A take that starts meanwhile is never touched.
    public func giveUpOnTranscription(after limit: Duration) async -> Bool {
        await giveUpOnTranscription(after: limit, clock: ContinuousClock())
    }

    func giveUpOnTranscription(after limit: Duration, clock: some Clock<Duration>) async -> Bool {
        guard case .transcribing = state, let oldest = jobs.keys.min() else { return false }
        guard (try? await Task.sleep(for: limit, clock: clock)) != nil else { return false }
        return await abandon(oldest)
    }

    private func abandon(_ id: UInt64) async -> Bool {
        guard case .transcribing = state, let job = jobs[id] else { return false }
        ParolaLog.notice(.dictation, "final transcription abandoned in \(mode)")
        let stopStillRunning = job.take == nil && endInFlight
        await dropTakes([id])
        await publishState()
        if stopStillRunning {
            endToken &+= 1
            await finishEnding(endToken)
        }
        return true
    }

    private func dropTakes(_ ids: [UInt64], cancelling: Bool = true) async {
        for id in ids {
            guard let job = jobs.removeValue(forKey: id) else { continue }
            if let interval = job.pressToInsert { Self.signposter.endInterval("press-to-insert", interval) }
            processing -= 1
            job.settle.finish()
            if cancelling {
                job.finalizing?.cancel()
                completions[id]?.cancel()
                await job.take?.discard()
            }
        }
        resumeDrainWaitersIfIdle()
    }

    /// The front end calls this while the press's start downloads the model; a release during the download then ends the take quietly.
    public func startIsWaitingForModel() {
        if startInFlight { startWaitsForModel = true }
    }

    public func levelMeter() async -> LevelMeter? {
        await recorder.levelMeter()
    }

    public func partials() async -> AsyncStream<String> {
        await recorder.partials()
    }

    func handle(_ event: HotkeyEvent, capturedAt: Date = Date()) async {
        guard !shutDown else { return }
        switch event {
        case .press:
            pressOwner = nil
        case .release:
            break
        case .cancel:
            await withdrawLatestPress(capturedAt: capturedAt)
            return
        }
        if startInFlight {
            if case .release = event {
                releaseDuringStart = true
                releaseDuringStartAt = capturedAt
            }
            // A press while the start is in flight would pass the .idle guard and
            // double-start the recorder, orphaning the first session.
            return
        }
        if endInFlight {
            deferEvent(event, at: capturedAt)
            return
        }
        switch mode {
        case .pushToTalk:
            await handlePushToTalk(event)
        case .toggle:
            await handleToggle(event)
        case .hybrid:
            await handleHybrid(event, capturedAt: capturedAt)
        }
    }

    private func handlePushToTalk(_ event: HotkeyEvent) async {
        switch event {
        case .press:
            await beginListening()
        case .release:
            await finishListening()
        case .cancel:
            break
        }
    }

    private func handleToggle(_ event: HotkeyEvent) async {
        guard case .press = event else { return }
        if isListening {
            await finishListening()
        } else {
            await beginListening()
        }
    }

    private func handleHybrid(_ event: HotkeyEvent, capturedAt: Date) async {
        switch event {
        case .press:
            // Only a press that starts a session may move the hold clock: an intent press
            // landing mid-hold would otherwise make the real key-up read as a quick tap.
            guard !isListening else { return }
            pressStartedAt = capturedAt
            hybridLocked = false
            await beginListening()
        case .release:
            guard isListening else { return }
            let held = pressStartedAt.map { capturedAt.timeIntervalSince($0) } ?? 0
            pressStartedAt = nil
            if hybridLocked {
                hybridLocked = false
                await finishListening()
                return
            }
            if held >= Self.hybridHoldThreshold {
                await finishListening()
            } else {
                hybridLocked = true
            }
        case .cancel:
            break
        }
    }

    /// Only the press that began the live take can withdraw it. A press that stopped a take or was ignored (during a listening push-to-talk take, or a locked hybrid one) leaves the take alone.
    private func withdrawLatestPress(capturedAt: Date) async {
        if endInFlight {
            deferEvent(.cancel, at: capturedAt)
            return
        }
        guard let owned = pressOwner, owned == generation else { return }
        pressOwner = nil
        if isListening {
            await cancelListening()
        } else if startInFlight {
            generation &+= 1
            await announceDroppedStart()
        }
    }

    /// A dropped start moves no state, so nothing is published, yet while idle the front end may be showing the press as starting.
    private func announceDroppedStart() async {
        if state == .idle { await onStateChange(.idle) }
    }

    private func beginListening() async {
        guard !isListening else { return }
        let toCapture = Self.signposter.beginInterval("press-to-capture")
        let toInsert = Self.signposter.beginInterval("press-to-insert")
        var captureUp = false
        defer {
            if !captureUp {
                Self.signposter.endInterval("press-to-capture", toCapture)
                Self.signposter.endInterval("press-to-insert", toInsert)
            }
        }
        endedBecause = nil
        if case .failed = state { resting = .idle }
        generation &+= 1
        let myGeneration = generation
        pressOwner = myGeneration
        startInFlight = true
        startWaitsForModel = false
        releaseDuringStart = false
        stopRequestedDuringStart = false
        holdsNextTake = false
        let configuration = await configurationProvider?()
        await recorder.whenTakeEnds { [weak self] reason in
            Task { await self?.takeEndedByItself(reason, generation: myGeneration) }
        }
        // After startInFlight: a press during this await must hit handle's start-in-flight guard.
        await willListen?()
        guard myGeneration == generation else {
            startInFlight = false
            return
        }
        if let session = mediaSession {
            let config = await mediaConfigProvider?() ?? .none
            await session.enterRecording(config: config, holder: .dictation)
            if myGeneration != generation {
                startInFlight = false
                await session.exitRecording(holder: .dictation)
                return
            }
        }
        do {
            if let configuration {
                try await recorder.start(configuration: configuration)
            } else {
                try await recorder.start()
            }
        } catch {
            if error is CancellationError {
                ParolaLog.info(.dictation, "dictation start was cancelled in \(mode)")
            } else {
                ParolaLog.error(
                    .dictation, "dictation recorder failed to start in \(mode)",
                    [.error: .error(error)]
                )
            }
            startInFlight = false
            // The media session was entered before the start, so it is left even when a teardown superseded this start.
            await mediaSession?.exitRecording(holder: .dictation)
            guard myGeneration == generation else { return }
            resting = .failed(error.localizedDescription)
            await publishState()
            return
        }
        startInFlight = false
        guard myGeneration == generation else {
            await mediaSession?.exitRecording(holder: .dictation)
            await recorder.stopAndDiscard()
            return
        }
        if startWaitsForModel, releaseDuringStart, mode != .toggle {
            startWaitsForModel = false
            releaseDuringStart = false
            releaseDuringStartAt = nil
            await mediaSession?.exitRecording(holder: .dictation)
            await recorder.stopAndDiscard()
            resting = .failed(FixedFailureText.dictationModelReady)
            await publishState()
            return
        }
        isListening = true
        captureBegan = .now
        Self.signposter.endInterval("press-to-capture", toCapture)
        captureUp = true
        if let stale = pressToInsert { Self.signposter.endInterval("press-to-insert", stale) }
        pressToInsert = toInsert
        captureConfiguration = configuration
        await publishState()
        if stopRequestedDuringStart {
            stopRequestedDuringStart = false
            releaseDuringStart = false
            releaseDuringStartAt = nil
            await finishListening()
            return
        }
        if releaseDuringStart {
            releaseDuringStart = false
            let releasedAt = releaseDuringStartAt ?? Date()
            releaseDuringStartAt = nil
            await handle(.release, capturedAt: releasedAt)
        }
    }

    /// The take's capture ended by itself, as a microphone that is gone does: it finishes as a stop would, and what it heard lands.
    private func takeEndedByItself(_ reason: String, generation taken: UInt64) async {
        guard taken == generation, !shutDown else { return }
        if startInFlight {
            endedBecause = reason
            stopRequestedDuringStart = true
            return
        }
        guard isListening else { return }
        ParolaLog.notice(.dictation, "dictation's take ended by itself in \(mode)")
        endedBecause = reason
        await finishListening()
    }

    private func finishListening() async {
        guard isListening else { return }
        generation &+= 1
        finishes &+= 1
        let id = finishes
        hybridLocked = false
        isListening = false
        processing += 1
        let token = beginEnding()
        let configuration = captureConfiguration
        captureConfiguration = nil
        let (settled, settle) = AsyncStream<Void>.makeStream()
        let previous = lastSettled
        lastSettled = settled
        let holdsText = holdsNextTake
        holdsNextTake = false
        jobs[id] = Job(
            settle: settle, endedBecause: endedBecause, pressToInsert: pressToInsert, holdsText: holdsText,
            handsOver: configuration?.handover != nil
        )
        pressToInsert = nil
        endedBecause = nil
        // A held take didn't end at the user's hand, so whatever has focus now isn't where it was going.
        let binding = Task { await bindTake(configuration, readsTarget: !holdsText) }
        let startedAt = ContinuousClock.now
        let endedAt = Date()
        let captured = captureBegan.map { $0.duration(to: startedAt) } ?? .zero
        captureBegan = nil
        let release = Self.signposter.beginInterval("release-to-insert")
        await publishState()
        await mediaSession?.exitRecording(holder: .dictation)
        let take: DictationTake
        do {
            take = try await recorder.stopCapture()
        } catch {
            binding.cancel()
            Self.signposter.endInterval("release-to-insert", release)
            await failJob(id, error, startedAt: startedAt)
            await finishEnding(token)
            return
        }
        guard jobs[id] != nil else {
            binding.cancel()
            Self.signposter.endInterval("release-to-insert", release)
            await take.discard()
            await finishEnding(token)
            return
        }
        let finalizing = Task { try await take.finalize() }
        jobs[id]?.take = take
        jobs[id]?.finalizing = finalizing
        completions[id] = Task {
            await complete(
                id, take: take, finalizing: finalizing, binding: binding, after: previous, startedAt: startedAt,
                endedAt: endedAt, captured: captured, release: release
            )
            completions[id] = nil
        }
        await finishEnding(token)
    }

    private func bindTake(_ configuration: DictationPipelineConfiguration?, readsTarget: Bool) async -> TakeBinding {
        guard let configuration else { return .insertion(DictationTakeBinding(postProcessor: postProcessor, inserter: inserter)) }
        guard configuration.bind != nil || configuration.handover != nil else {
            return .insertion(DictationTakeBinding(postProcessor: configuration.postProcessor, inserter: inserter))
        }
        let target = readsTarget && configuration.readsTarget ? await targetProvider?(configuration) : nil
        if let handover = configuration.handover { return .handover(handover(target)) }
        var binding = configuration.bind?(target) ?? DictationTakeBinding(postProcessor: configuration.postProcessor, inserter: inserter)
        binding.target = target
        return .insertion(binding)
    }

    private func complete(
        _ id: UInt64,
        take: DictationTake,
        finalizing: Task<String, any Error>,
        binding: Task<TakeBinding, Never>,
        after previous: AsyncStream<Void>?,
        startedAt: ContinuousClock.Instant,
        endedAt: Date,
        captured: Duration,
        release: OSSignpostIntervalState
    ) async {
        defer { Self.signposter.endInterval("release-to-insert", release) }
        let finalize = Self.signposter.beginInterval("finalize")
        let raw = await finalizing.result
        Self.signposter.endInterval("finalize", finalize)
        if let previous { for await _ in previous {} }
        guard let holdsText = jobs[id]?.holdsText else { return }
        let bound: DictationTakeBinding
        switch await binding.value {
        case .insertion(let insertion):
            bound = insertion
        case .handover(let handover):
            await handOver(id, take: take, heard: raw, to: handover, holdsText: holdsText, startedAt: startedAt)
            return
        }
        var rawText = ""
        var finalText = ""
        var outcome = DictationOutcome.empty
        var cleanupFailure: DictationCleanupFailure?
        var edit: DictationEdit?
        var styleID: String?
        var dropped = false
        do {
            rawText = try raw.get().trimmingCharacters(in: .whitespacesAndNewlines)
            if !rawText.isEmpty, jobs[id] != nil {
                let processed = await bound.postProcessor.processReporting(rawText)
                finalText = processed.textToInsert
                cleanupFailure = processed.cleanupFailure
                edit = processed.edit
                styleID = processed.styleID
                if !finalText.isEmpty, holdsText {
                    outcome = .notInserted(reason: FixedFailureText.dictationHeldForLock)
                } else if !finalText.isEmpty, jobs[id] != nil {
                    let insert = Self.signposter.beginInterval("insert")
                    defer { Self.signposter.endInterval("insert", insert) }
                    do {
                        try await bound.inserter.insert(finalText)
                        outcome = .inserted
                    } catch is CancellationError {
                        dropped = true
                    } catch {
                        outcome = .onClipboard(reason: error.localizedDescription)
                        if jobs[id] != nil { noteFailure(error, startedAt: startedAt) }
                    }
                }
            }
        } catch is CancellationError {
            dropped = true
        } catch {
            outcome = .notInserted(reason: error.localizedDescription)
            if jobs[id] != nil { noteFailure(error, startedAt: startedAt) }
        }
        guard let job = jobs.removeValue(forKey: id) else { return }
        if let interval = job.pressToInsert { Self.signposter.endInterval("press-to-insert", interval) }
        processing -= 1
        job.settle.finish()
        let details = dropped ? nil : await take.details()
        // A take that ended by itself says so once what it heard landed; one that landed nothing already rests on its failure.
        if details?.endedEarly == true, job.endedBecause == nil, outcome == .inserted {
            resting = .failed(FixedFailureText.dictationStoppedInserted)
        }
        if outcome == .notInserted(reason: FixedFailureText.dictationHeldForLock) {
            resting = .failed(FixedFailureText.dictationHeldForLock)
        }
        if let reason = job.endedBecause {
            let micGone = reason == FixedFailureText.microphoneStoppedSending
            switch outcome {
            case .inserted:
                resting = .failed(micGone ? FixedFailureText.dictationMicStoppedInserted : FixedFailureText.dictationStoppedInserted)
            case .empty where micGone:
                resting = .failed(FixedFailureText.microphoneStoppedSending)
            default:
                break
            }
        }
        if dropped {
            await take.discard()
        } else if let onTakeFinished, let details {
            let report = DictationTakeReport(
                endedAt: endedAt, duration: captured / .seconds(1),
                target: bound.target, rawText: rawText, finalText: bound.inserter.textAsInserted(finalText), outcome: outcome,
                details: details,
                cleanupFailure: cleanupFailure,
                edit: edit,
                translatesInto: bound.translatesInto,
                styleID: styleID
            )
            await onTakeFinished(report)
        }
        await publishState()
        resumeDrainWaitersIfIdle()
    }

    /// The end of a take that is no dictation.
    private func handOver(
        _ id: UInt64, take: DictationTake, heard raw: Result<String, any Error>, to handover: DictationHandover, holdsText: Bool,
        startedAt: ContinuousClock.Instant
    ) async {
        var words = ""
        var missed: DictationOutcome?
        do {
            words = try raw.get().trimmingCharacters(in: .whitespacesAndNewlines)
            if words.isEmpty {
                missed = .empty
            } else if holdsText {
                missed = .notInserted(reason: FixedFailureText.dictationHeldForLock)
            } else if jobs[id] != nil {
                await handover.words(words)
            }
        } catch is CancellationError {
        } catch {
            missed = .notInserted(reason: error.localizedDescription)
            if jobs[id] != nil { noteFailure(error, startedAt: startedAt) }
        }
        guard let job = jobs.removeValue(forKey: id) else { return }
        if let interval = job.pressToInsert { Self.signposter.endInterval("press-to-insert", interval) }
        processing -= 1
        job.settle.finish()
        await take.discard()
        if missed == .notInserted(reason: FixedFailureText.dictationHeldForLock) {
            resting = .failed(FixedFailureText.dictationHeldForLock)
        } else if missed == .empty, job.endedBecause == FixedFailureText.microphoneStoppedSending {
            resting = .failed(FixedFailureText.microphoneStoppedSending)
        }
        if let missed { await handover.missed(missed, words) }
        await publishState()
        resumeDrainWaitersIfIdle()
    }

    private func resumeDrainWaitersIfIdle() {
        guard processing == 0 else { return }
        let waiters = drainWaiters
        drainWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private func noteFailure(_ error: any Error, startedAt: ContinuousClock.Instant) {
        ParolaLog.error(
            .dictation, "dictation finish failed in \(mode)",
            [.elapsed: .duration(startedAt.duration(to: .now)), .error: .error(error)]
        )
        resting = .failed(error.localizedDescription)
    }

    private func failJob(_ id: UInt64, _ error: any Error, startedAt: ContinuousClock.Instant) async {
        guard let job = jobs.removeValue(forKey: id) else { return }
        if let interval = job.pressToInsert { Self.signposter.endInterval("press-to-insert", interval) }
        processing -= 1
        job.settle.finish()
        noteFailure(error, startedAt: startedAt)
        await publishState()
        resumeDrainWaitersIfIdle()
    }

    private func publishState() async {
        let next: State
        if isListening {
            next = .listening
        } else if processing > 0 {
            next = .transcribing
        } else {
            next = resting
        }
        guard next != state else { return }
        ParolaLog.debug(.dictation, "dictation state → \(next)")
        state = next
        await onStateChange(next)
    }
}
