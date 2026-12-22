import AVFoundation
import Foundation
import ParolaCore
import ParolaDictation
import UIKit
import WidgetKit

@MainActor
protocol DictationKeepAlive {
    func start() throws
    func stop()
}

/// An input tap that discards its buffers; running it is what lets the app keep the microphone from the background.
@MainActor
final class AudioEngineKeepAlive: DictationKeepAlive {
    private var engine: AVAudioEngine?

    func start() throws {
        guard engine == nil else { return }
        let engine = AVAudioEngine()
        engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: nil, block: Self.discard)
        try engine.start()
        self.engine = engine
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    private nonisolated static func discard(_ buffer: AVAudioPCMBuffer, _ time: AVAudioTime) {}
}

/// Asks iOS to let the app finish once nothing else keeps it running; whoever starts it ends it.
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { self.end() }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

@MainActor
@Observable
final class DictationSession {
    enum Phase: Equatable {
        case off, starting, ready, listening, working
    }

    private(set) var phase: Phase = .off
    /// When an idle session ends on its own; nil while an utterance runs.
    private(set) var endsAt: Date?
    var notice: String?
    var showsScreen = false
    var takeRefusal: String?

    @ObservationIgnored var store = DictationStore()
    @ObservationIgnored var audioSession: any RecordingAudioSessioning = RecordingAudioSession()
    @ObservationIgnored var keepAlive: any DictationKeepAlive = AudioEngineKeepAlive()
    @ObservationIgnored var makeStreamingSession: () -> any StreamingTranscriber = {
        StreamingTranscriberFactory.make(persistAudio: false, waitsForModelOnStop: true, purpose: .dictation)
    }
    @ObservationIgnored var requestMicrophonePermission: () async -> Bool = {
        await AVAudioApplication.requestRecordPermission()
    }
    @ObservationIgnored var modelIsInstalled: (String) -> Bool = { ModelStore.shared.isInstalled($0) }
    @ObservationIgnored var prewarm: (String) async -> Void = { await StreamingTranscriberFactory.prewarm(modelName: $0) }
    @ObservationIgnored var isTakeInProgress: @MainActor () -> Bool = { false }
    @ObservationIgnored var isPlaybackRunning: @MainActor () -> Bool = { false }
    @ObservationIgnored var isInBackground: @MainActor () -> Bool = { UIApplication.shared.applicationState == .background }
    @ObservationIgnored var endLiveCaptions: @MainActor () async -> Void = {}
    @ObservationIgnored var reportRefusal: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored var onEnded: @MainActor () -> Void = {}
    @ObservationIgnored var options: @MainActor () -> TranscriptionOptions = { TranscriptionOptions() }
    @ObservationIgnored var processText: @MainActor () -> (@Sendable (String) async -> String) = { { $0 } }
    /// Keeps the text in the library, delivered or not; the transcript is the one it was written from.
    @ObservationIgnored var saveText: @MainActor (String, Transcript) async -> Void = { _, _ in }
    @ObservationIgnored var announce: (DictationSignal) -> Void = { signal in
        signal.post()
        ControlCenter.shared.reloadControls(ofKind: DictationShared.controlKind)
    }
    @ObservationIgnored var idleTimeout: Duration = .seconds(300)
    @ObservationIgnored var utteranceLimit: Duration = .seconds(120)
    @ObservationIgnored var workingLimit: Duration = .seconds(60)
    /// A little past the two minutes the engine waits for a model still loading at the stop.
    @ObservationIgnored var modelWaitLimit: Duration = .seconds(130)
    @ObservationIgnored var tickInterval: Duration = .seconds(1)
    @ObservationIgnored var sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    @ObservationIgnored var observesSignals = true
    @ObservationIgnored var observesAudioEvents = true
    @ObservationIgnored var runsHeartbeat = true

    @ObservationIgnored private var listener: DictationSignalListener?
    @ObservationIgnored private var audioObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    @ObservationIgnored private var limitTask: Task<Void, Never>?
    @ObservationIgnored private var heartbeatTask: Task<Void, Never>?
    @ObservationIgnored private var utteranceTask: Task<Void, Never>?
    @ObservationIgnored private var drainTimer: Task<Void, Never>?
    @ObservationIgnored private var streaming: (any StreamingTranscriber)?
    @ObservationIgnored private var sessionID: String?
    @ObservationIgnored private var utteranceID: String?
    @ObservationIgnored private var utteranceToken: UUID?
    @ObservationIgnored private var drainingToken: UUID?
    @ObservationIgnored private var modelIsLoaded = false
    @ObservationIgnored private var lastBeat = Date.distantPast

    var isActive: Bool { phase != .off }
    var isCapturing: Bool { phase == .listening || phase == .working }
    var blocksCaptions: Bool { phase == .starting || isCapturing }

    func open() async {
        notice = nil
        takeRefusal = nil
        showsScreen = true
        guard !isTakeInProgress() else {
            refuse(String(localized: "Finish the recording first, then dictate."), duringTake: true)
            return
        }
        guard phase == .off else {
            startPendingRequest()
            return
        }
        phase = .starting
        let session = UUID().uuidString
        sessionID = session
        store.updateState { DictationHandshake.open(&$0, session: session) }
        announce(.changed)
        await endLiveCaptions()
        let allowed = await requestMicrophonePermission()
        guard phase == .starting else { return }
        guard allowed else {
            phase = .off
            store.updateState { DictationHandshake.end(&$0) }
            refuse(String(localized: "Microphone access is off. Turn it on in Settings to dictate."))
            return
        }
        guard !isTakeInProgress() else {
            phase = .off
            store.updateState { DictationHandshake.end(&$0) }
            refuse(String(localized: "Finish the recording first, then dictate."), duringTake: true)
            return
        }
        do {
            try audioSession.activate(mixingWithOthers: true)
            try keepAlive.start()
        } catch {
            keepAlive.stop()
            audioSession.deactivate(keepingPlayback: isPlaybackRunning())
            phase = .off
            store.updateState { DictationHandshake.end(&$0) }
            refuse(String(localized: "Parola couldn’t start the microphone."))
            return
        }
        store.updateState { $0.phase = .ready }
        phase = .ready
        observeSignals()
        observeAudioEvents()
        announce(.changed)
        if let model = options().model { Task { [prewarm] in await prewarm(model) } }
        startHeartbeat()
        startPendingRequest()
        if phase == .ready { scheduleIdleEnd() }
    }

    func end() {
        Task { await endAndWait() }
    }

    /// Ends the session; an utterance in flight is stopped and its text still reaches the keyboard.
    func endAndWait() async {
        listener = nil
        audioObservers.forEach { NotificationCenter.default.removeObserver($0) }
        audioObservers = []
        guard phase != .off else { return }
        cancelTimers()
        let wasStarting = phase == .starting
        let draining = isCapturing ? streaming : nil
        let writing = utteranceTask
        let backgroundTime = draining == nil ? nil : BackgroundTime("Dictation")
        if let draining, let id = utteranceID, let token = utteranceToken {
            drainingToken = token
            drainTimer = Task { [weak self] in
                guard let sleep = self?.sleep, let limit = self?.workingLimit else { return }
                do { try await sleep(limit) } catch { return }
                guard !Task.isCancelled else { return }
                writing?.cancel()
                await draining.cancel()
                self?.finishWithFailure(id: id, token: token, reason: Self.tookTooLong)
            }
        } else {
            utteranceTask?.cancel()
            if let streaming { Task { await streaming.cancel() } }
        }
        utteranceTask = nil
        streaming = nil
        utteranceID = nil
        utteranceToken = nil
        phase = .off
        endsAt = nil
        sessionID = nil
        showsScreen = false
        if wasStarting, let request = store.readRequest().id {
            store.updateState {
                DictationHandshake.fail(
                    &$0, id: request, message: String(localized: "Parola stopped dictating. Tap the mic to try again."),
                    current: request, now: Date()
                )
            }
        }
        if let draining { await draining.stopCapturing() }
        keepAlive.stop()
        audioSession.deactivate(keepingPlayback: isPlaybackRunning())
        store.updateState { DictationHandshake.end(&$0) }
        announce(.changed)
        onEnded()
        guard let draining else { return }
        Task {
            await draining.stop()
            await writing?.value
            backgroundTime?.end()
        }
    }

    /// A fresh process never owns a session, so whatever the file says is left over from one that died.
    func resetStaleState() {
        guard phase == .off else { return }
        let wasStale = store.readState().phase != .off
        guard wasStale else { return }
        store.updateState { DictationHandshake.end(&$0) }
        announce(.changed)
    }

    func handle(_ signal: DictationSignal) {
        switch signal {
        case .start:
            if phase == .listening, store.readRequest().id != utteranceID {
                stopUtterance()
            } else {
                startPendingRequest()
            }
        case .stop: stopUtterance()
        case .end: checkEndRequest()
        case .changed: break
        }
    }

    /// The keyboard's End key; only a request naming this session counts, so an old one can't end a new session.
    func checkEndRequest() {
        guard phase != .off, DictationHandshake.endRequested(store.readRequest(), session: sessionID) else { return }
        end()
    }

    /// Runs on the keep-alive tick: a stop the keyboard wrote to the file counts even if its notification was lost.
    func checkStopRequest() {
        guard phase == .listening, DictationHandshake.stopRequested(store.readRequest(), utterance: utteranceID) else { return }
        stopUtterance()
    }

    private func refuse(_ message: String, duringTake: Bool = false) {
        notice = message
        if duringTake { takeRefusal = message }
        if let id = store.readRequest().id {
            store.updateState { DictationHandshake.fail(&$0, id: id, message: message, current: id, now: Date()) }
        }
        reportRefusal(message)
        announce(.changed)
    }

    private func startPendingRequest() {
        guard phase == .ready else { return }
        let request = store.readRequest()
        guard let id = store.updateState({ DictationHandshake.begin(&$0, request: request, now: Date()) }) else { return }
        let options = options()
        guard options.model.map(modelIsInstalled) ?? true else {
            let message = String(localized: "Download a model in Parola before you dictate.")
            notice = message
            store.updateState { DictationHandshake.fail(&$0, id: id, message: message, current: id, now: Date()) }
            reportRefusal(message)
            announce(.changed)
            return
        }
        idleTask?.cancel()
        notice = nil
        phase = .listening
        endsAt = nil
        utteranceID = id
        let token = UUID()
        utteranceToken = token
        modelIsLoaded = false
        announce(.changed)
        let session = makeStreamingSession()
        streaming = session
        armLimit(utteranceLimit) { $0.stopUtterance() }
        utteranceTask = Task { [weak self] in
            var heard: Transcript?
            var failure: String?
            var needsApp = false
            do {
                let events = try await session.start(options: options, speakerLabeler: nil, downloadProgress: nil)
                self?.modelLoaded(token: token)
                for await event in events {
                    switch event {
                    case .finished(let transcript):
                        heard = transcript
                        // The engine names no model when it gave up waiting for one.
                        if transcript.modelName.isEmpty { failure = Self.tookTooLong }
                    case .failed(let text): failure = FailureText.reason(text)
                    default: break
                    }
                }
            } catch {
                failure = FailureText.message(for: error)
                needsApp = error is StreamingCaptureFailed && self?.isInBackground() == true
                ParolaLog.error(.audioCapture, "dictation take failed", [.error: .error(error)])
            }
            guard !Task.isCancelled else { return }
            if needsApp {
                self?.reopen(id: id, token: token)
            } else {
                await self?.complete(id: id, token: token, heard: heard, failure: failure)
            }
        }
    }

    private func stopUtterance() {
        guard phase == .listening, let session = streaming else { return }
        phase = .working
        store.updateState { DictationHandshake.working(&$0) }
        announce(.changed)
        armLimit(modelIsLoaded ? workingLimit : modelWaitLimit) { $0.abandonUtterance() }
        Task { await session.stop() }
    }

    private func modelLoaded(token: UUID) {
        guard token == utteranceToken else { return }
        modelIsLoaded = true
        if phase == .working { armLimit(workingLimit) { $0.abandonUtterance() } }
    }

    private func abandonUtterance() {
        guard phase == .working || phase == .listening, let id = utteranceID, let token = utteranceToken else { return }
        utteranceTask?.cancel()
        utteranceTask = nil
        if let streaming {
            self.streaming = nil
            Task { await streaming.cancel() }
        }
        finishWithFailure(id: id, token: token, reason: Self.tookTooLong)
    }

    private func isCurrent(_ token: UUID?) -> Bool {
        guard let token else { return false }
        return token == utteranceToken || token == drainingToken
    }

    private func complete(id: String, token: UUID, heard: Transcript?, failure: String?) async {
        guard let heard, !heard.text.isEmpty else {
            if let failure {
                finishWithFailure(id: id, token: token, reason: failure)
            } else {
                deliver("", id: id, token: token)
            }
            return
        }
        let processed = await processText()(heard.text)
        deliver(processed, id: id, token: token)
        if !processed.isEmpty { await saveText(processed, heard) }
    }

    private func deliver(_ text: String, id: String, token: UUID) {
        guard isCurrent(token) else { return }
        let current = store.readRequest().id
        store.updateState { DictationHandshake.finish(&$0, id: id, text: text, current: current, now: Date()) }
        settle(token: token)
    }

    /// The mic wouldn't start from the background; the keyboard opens Parola for this utterance, as it does without a session.
    private func reopen(id: String, token: UUID) {
        guard isCurrent(token) else { return }
        store.updateState { DictationHandshake.needsApp(&$0, id: id) }
        settle(token: token)
    }

    private static var tookTooLong: String { String(localized: "Writing it down took too long. Try again.") }

    private func finishWithFailure(id: String, token: UUID, reason: String) {
        guard isCurrent(token) else { return }
        let message = String(localized: "Couldn’t write that down. Open Parola to see why.")
        let current = store.readRequest().id
        store.updateState { DictationHandshake.fail(&$0, id: id, message: message, current: current, now: Date()) }
        if showsScreen { notice = reason } else { reportRefusal(reason) }
        settle(token: token)
    }

    private func settle(token: UUID?) {
        if token == drainingToken, token != utteranceToken {
            drainTimer?.cancel()
            drainingToken = nil
            announce(.changed)
            return
        }
        limitTask?.cancel()
        streaming = nil
        utteranceTask = nil
        utteranceID = nil
        utteranceToken = nil
        phase = .ready
        announce(.changed)
        startPendingRequest()
        if phase == .ready { scheduleIdleEnd() }
    }

    private func armLimit(_ limit: Duration, then action: @escaping @MainActor (DictationSession) -> Void) {
        limitTask?.cancel()
        limitTask = Task { [weak self] in
            guard let sleep = self?.sleep else { return }
            do { try await sleep(limit) } catch { return }
            guard !Task.isCancelled, let self else { return }
            action(self)
        }
    }

    private func cancelTimers() {
        idleTask?.cancel()
        idleTask = nil
        limitTask?.cancel()
        limitTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
    }

    private func scheduleIdleEnd() {
        idleTask?.cancel()
        let timeout = idleTimeout
        let until = Date().addingTimeInterval(Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18)
        endsAt = until
        store.updateState { DictationHandshake.idle(&$0, until: until) }
        announce(.changed)
        idleTask = Task { [weak self] in
            guard let sleep = self?.sleep else { return }
            do { try await sleep(timeout) } catch { return }
            guard !Task.isCancelled, let self, phase == .ready else { return }
            await endAndWait()
        }
    }

    private func startHeartbeat() {
        guard runsHeartbeat else { return }
        heartbeatTask?.cancel()
        let interval = tickInterval
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let sleep = self?.sleep else { return }
                do { try await sleep(interval) } catch { return }
                guard let self, phase != .off else { return }
                checkStopRequest()
                checkEndRequest()
                if Date().timeIntervalSince(lastBeat) >= 5 {
                    lastBeat = Date()
                    store.updateState { _ in }
                }
            }
        }
    }

    private func observeSignals() {
        guard observesSignals, listener == nil else { return }
        listener = DictationSignalListener { [weak self] signal in
            Task { @MainActor in self?.handle(signal) }
        }
    }

    private func observeAudioEvents() {
        guard observesAudioEvents, audioObservers.isEmpty else { return }
        let center = NotificationCenter.default
        audioObservers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
                guard began else { return }
                MainActor.assumeIsolated { self?.end() }
            },
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.routeChanged() }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.end() }
            },
        ]
    }

    private func routeChanged() {
        guard phase != .off else { return }
        keepAlive.stop()
        do { try keepAlive.start() } catch {
            end()
            return
        }
        guard phase == .listening, let session = streaming else { return }
        Task { try? await session.restartCapture() }
    }
}

enum DictationText {
    static func process(
        _ text: String, language: String?, words: [FindReplaceRule], hits: WordRuleHits? = nil, snippets: [Snippet] = []
    ) async -> String {
        var out = text
        let rules = FindReplacePostProcessor(rules: words, hits: hits)
        if !rules.isEmpty { out = await rules.process(out) }
        if snippets.contains(where: \.enabled) { out = await SnippetExpander(snippets: snippets).process(out) }
        return PromptDictationProcessor.rewritten(out, language: language).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
