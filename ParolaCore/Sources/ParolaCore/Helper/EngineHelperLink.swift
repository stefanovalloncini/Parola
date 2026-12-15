import Foundation
import os

/// One connection to a helper process. Once it ends, the next job opens another, which starts a new helper.
protocol HelperChannel: Sendable {
    func send(_ request: HelperRequest)
    /// Ends the helper's process at once, for one that stopped answering.
    func terminate()
}

/// Opens a connection to the helper; `receive` hears its events in order and `ended` is called once it is gone.
/// Neither is called before `open` returns. Nil when there is no helper to start.
typealias HelperChannelOpener = @Sendable (
    _ receive: @escaping @Sendable (HelperEvent) -> Void,
    _ ended: @escaping @Sendable () -> Void
) -> (any HelperChannel)?

/// The app's end of the helper process that runs file transcription and the downloaded language model. It starts the
/// helper with the first job, hands it jobs and routes back what they report. A helper that crashes or stops answering
/// ends the jobs it held with an error, and the next job starts a new one. When no helper starts at all, the proxies run
/// their engines in the app for the rest of the launch.
public final class EngineHelperLink: Sendable {
    /// The helper exits after this long without a job, and its memory goes back to the system.
    public static let idleExit: Duration = .seconds(60)
    /// A helper that answers nothing for this long while a job runs is ended, and its jobs with it.
    static let answerLimit: Duration = .seconds(60)
    static let pingEvery = 5

    /// The defaults key that keeps the engines in the app, for a diagnosis.
    public static let inAppDefaultsKey = "parola.enginesInApp"

    struct Outcome: Sendable {
        let transcript: Transcript?
        let channel: Int
    }

    private struct Job {
        let work: HelperWork
        var channel: Int
        var started = false
        var resent = false
        let receive: @Sendable (HelperProgress) -> Void
        let finish: @Sendable (Result<Outcome, any Error>) -> Void
    }

    private struct State {
        var channel: (any HelperChannel)?
        var channelID = 0
        var heard = false
        var everHeard = false
        var unavailable = false
        var jobs: [Int: Job] = [:]
        var waiting: Set<Int> = []
        var cancelledEarly: Set<Int> = []
        var lastJob = 0
        var lastOwner = 0
        var lastHeard = ContinuousClock.now
        var ticking = false
        var ticks = 0
        var callActiveSent = false
        var helperRuns = 0
        var endObservers: [@Sendable () -> Void] = []
    }

    private let open: HelperChannelOpener
    private let callYield: CallYield
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(callYield: CallYield = .shared, open: @escaping HelperChannelOpener) {
        self.callYield = callYield
        self.open = open
    }

    /// Calls `handler` each time a helper process ends, after the jobs it held have ended.
    public func onHelperEnded(_ handler: @escaping @Sendable () -> Void) {
        state.withLock { $0.endObservers.append(handler) }
    }

    var isUnavailable: Bool {
        state.withLock { $0.unavailable }
    }

    func newOwner() -> Int {
        state.withLock { state in
            state.lastOwner &+= 1
            return state.lastOwner
        }
    }

    /// Whether the helper `channel` reached is still running.
    func isRunning(_ channel: Int) -> Bool {
        state.withLock { $0.channel != nil && $0.channelID == channel }
    }

    /// Runs `work` in the helper, starting one if none runs, and hands its progress to `receive`. Throws the job's own
    /// error, `HelperStopped` when the helper ended first, or `HelperUnavailable` when no helper can start.
    func run(
        _ work: HelperWork,
        startsHelper: Bool = true,
        receive: @escaping @Sendable (HelperProgress) -> Void = { _ in }
    ) async throws -> Outcome {
        let job = state.withLock { state in
            state.lastJob &+= 1
            state.waiting.insert(state.lastJob)
            return state.lastJob
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                start(job, work, startsHelper: startsHelper, receive: receive) { continuation.resume(with: $0) }
            }
        } onCancel: {
            cancel(job)
        }
    }

    /// Sends `work` only to a helper that is already running, and waits for it; nil when none runs.
    func runIfRunning(_ work: HelperWork) async throws -> Outcome? {
        do {
            return try await run(work, startsHelper: false)
        } catch is HelperNotRunning {
            return nil
        }
    }

    /// Asks the helper to stop the jobs `owner` has in flight.
    func cancelJobs(of owner: Int) {
        let jobs = state.withLock { state in state.jobs.filter { $0.value.work.owner == owner }.map(\.key) }
        for job in jobs { cancel(job) }
    }

    /// Tells a running helper to free what `owner` held; a helper that has ended already freed it.
    func release(_ owner: Int) {
        let channel = state.withLock { $0.channel }
        channel?.send(.release(owner: owner))
    }

    // MARK: - Jobs

    private func start(
        _ job: Int,
        _ work: HelperWork,
        startsHelper: Bool,
        receive: @escaping @Sendable (HelperProgress) -> Void,
        finish: @escaping @Sendable (Result<Outcome, any Error>) -> Void
    ) {
        enum Next {
            case fail(any Error)
            case send(any HelperChannel, [HelperRequest], startsTicking: Bool)
        }
        let next = state.withLock { state -> Next in
            state.waiting.remove(job)
            if state.cancelledEarly.remove(job) != nil { return .fail(CancellationError()) }
            if !startsHelper, state.channel == nil { return .fail(HelperNotRunning()) }
            guard let (channel, opening) = connect(&state) else { return .fail(HelperUnavailable()) }
            state.jobs[job] = Job(work: work, channel: state.channelID, receive: receive, finish: finish)
            state.lastHeard = .now
            let startsTicking = !state.ticking
            state.ticking = true
            return .send(channel, opening + [.start(job: job, work: work)], startsTicking: startsTicking)
        }
        switch next {
        case .fail(let error):
            finish(.failure(error))
        case .send(let channel, let requests, let startsTicking):
            for request in requests { channel.send(request) }
            if startsTicking { Task { await self.watch() } }
        }
    }

    /// The running helper's channel, opening one when none runs; the requests a new helper needs before any job.
    private func connect(_ state: inout State) -> (any HelperChannel, [HelperRequest])? {
        if state.unavailable { return nil }
        if let channel = state.channel { return (channel, []) }
        let id = state.channelID &+ 1
        let opened = open(
            { [weak self] event in self?.received(event, on: id) },
            { [weak self] in self?.ended(id) }
        )
        guard let opened else {
            markUnavailable(&state)
            return nil
        }
        state.channel = opened
        state.channelID = id
        state.heard = false
        state.helperRuns = 0
        let callActive = callYield.current.callActive
        state.callActiveSent = callActive
        return (opened, callActive ? [.callActive(true)] : [])
    }

    private func markUnavailable(_ state: inout State) {
        guard !state.unavailable else { return }
        state.unavailable = true
        ParolaLog.error(.models, "the helper process didn't start; file transcription and the downloaded model run in the app until it quits")
    }

    private func cancel(_ job: Int) {
        let channel = state.withLock { state -> (any HelperChannel)? in
            guard let running = state.jobs[job] else {
                if state.waiting.contains(job) { state.cancelledEarly.insert(job) }
                return nil
            }
            return state.channelID == running.channel ? state.channel : nil
        }
        channel?.send(.cancel(job: job))
    }

    private func received(_ event: HelperEvent, on channel: Int) {
        let delivery = state.withLock { state -> (@Sendable () -> Void)? in
            guard state.channel != nil, state.channelID == channel else { return nil }
            state.heard = true
            state.everHeard = true
            state.lastHeard = .now
            switch event {
            case .started(let job):
                state.jobs[job]?.started = true
                return nil
            case .progress(let job, let progress):
                guard let receive = state.jobs[job]?.receive else { return nil }
                return { receive(progress) }
            case .finished(let job, let transcript):
                guard let ended = state.jobs.removeValue(forKey: job) else { return nil }
                return { ended.finish(.success(Outcome(transcript: transcript, channel: channel))) }
            case .failed(let job, let failure):
                guard let ended = state.jobs.removeValue(forKey: job) else { return nil }
                return { ended.finish(.failure(failure.error)) }
            case .pong:
                return nil
            case .yieldingRuns(let runs):
                let delta = runs - state.helperRuns
                state.helperRuns = runs
                return { [callYield] in callYield.countRuns(delta) }
            }
        }
        delivery?()
    }

    /// A job the helper never started is sent once more to a new helper: the old one may have been exiting while idle.
    private func ended(_ channel: Int) {
        struct Ending {
            var failed: [(Job, any Error)] = []
            var resent: [(Int, HelperWork)] = []
            var runs = 0
            var observers: [@Sendable () -> Void] = []
        }
        let ending = state.withLock { state -> Ending? in
            guard state.channel != nil, state.channelID == channel else { return nil }
            state.channel = nil
            if !state.heard, !state.everHeard { markUnavailable(&state) }
            var ending = Ending(runs: state.helperRuns, observers: state.endObservers)
            state.helperRuns = 0
            for (id, job) in state.jobs where job.channel == channel {
                if state.unavailable {
                    state.jobs[id] = nil
                    ending.failed.append((job, HelperUnavailable()))
                } else if !job.started, !job.resent {
                    state.jobs[id]?.resent = true
                    ending.resent.append((id, job.work))
                } else {
                    state.jobs[id] = nil
                    ending.failed.append((job, HelperStopped()))
                }
            }
            return ending
        }
        guard let ending else { return }
        callYield.countRuns(-ending.runs)
        if !ending.failed.isEmpty {
            ParolaLog.error(.models, "the helper process ended during a job", [.count: .int(ending.failed.count)])
        }
        for (job, error) in ending.failed { job.finish(.failure(error)) }
        for (id, work) in ending.resent { resend(id, work) }
        for observer in ending.observers { observer() }
    }

    private func resend(_ job: Int, _ work: HelperWork) {
        enum Next {
            case none
            case fail(Job)
            case send(any HelperChannel, [HelperRequest])
        }
        let next = state.withLock { state -> Next in
            guard state.jobs[job] != nil else { return .none }
            guard let (channel, opening) = connect(&state) else {
                return state.jobs.removeValue(forKey: job).map(Next.fail) ?? .none
            }
            state.jobs[job]?.channel = state.channelID
            state.lastHeard = .now
            return .send(channel, opening + [.start(job: job, work: work)])
        }
        switch next {
        case .none: break
        case .fail(let job): job.finish(.failure(HelperUnavailable()))
        case .send(let channel, let requests): for request in requests { channel.send(request) }
        }
    }

    // MARK: - While jobs run

    /// Once a second while jobs run: hands a call's start or end to the helper, pings it, and ends one that stopped answering.
    private func watch() async {
        while true {
            try? await Task.sleep(for: .seconds(1))
            enum Step {
                case stop
                case send(any HelperChannel, [HelperRequest])
                case terminate(any HelperChannel)
            }
            let step = state.withLock { state -> Step in
                guard !state.jobs.isEmpty, let channel = state.channel else {
                    state.ticking = false
                    return .stop
                }
                if state.lastHeard.duration(to: .now) > Self.answerLimit {
                    state.lastHeard = .now
                    return .terminate(channel)
                }
                var requests: [HelperRequest] = []
                let callActive = callYield.current.callActive
                if callActive != state.callActiveSent {
                    state.callActiveSent = callActive
                    requests.append(.callActive(callActive))
                }
                state.ticks &+= 1
                if state.ticks % Self.pingEvery == 0 { requests.append(.ping(state.ticks)) }
                return .send(channel, requests)
            }
            switch step {
            case .stop:
                return
            case .send(let channel, let requests):
                for request in requests { channel.send(request) }
            case .terminate(let channel):
                ParolaLog.error(.models, "the helper process stopped answering; ending it")
                channel.terminate()
            }
        }
    }
}

extension EngineHelperLink: TranscriberHost {
    public func transcriber(
        for engineID: EngineID,
        store: ModelStore,
        local: @escaping @Sendable () -> any Transcriber
    ) -> any Transcriber {
        HelperTranscriber(engine: engineID, store: store, link: self, local: local)
    }
}
