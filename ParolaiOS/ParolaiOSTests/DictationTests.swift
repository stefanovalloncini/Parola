import Foundation
import os
import Testing
@testable import Parola
import ParolaCore

@Suite("Dictation handshake")
struct DictationHandshakeTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func answered(id: String, text: String, document: String? = "field-a") -> (DictationRequest, DictationState) {
        var request = DictationRequest()
        DictationHandshake.request(&request, id: id, document: document, now: now)
        var state = DictationState(phase: .ready)
        #expect(DictationHandshake.begin(&state, request: request, now: now) == id)
        DictationHandshake.finish(&state, id: id, text: text, current: request.id, now: now)
        return (request, state)
    }

    @Test("a text for an old utterance is not delivered")
    func staleTextIgnored() {
        let (_, state) = answered(id: "old", text: "hello")
        var request = DictationRequest()
        DictationHandshake.request(&request, id: "new", document: "field-a", now: now)
        #expect(DictationHandshake.delivery(request: request, state: state, document: "field-a", now: now) == .nothing)
    }

    @Test("a text is delivered once")
    func deliveredOnce() {
        var (request, state) = answered(id: "a", text: "hello")
        #expect(DictationHandshake.delivery(request: request, state: state, document: "field-a", now: now) == .insert("hello"))
        DictationHandshake.markDelivered(&request)
        #expect(DictationHandshake.delivery(request: request, state: state, document: "field-a", now: now) == .nothing)
        state.phase = .ready
        #expect(DictationHandshake.begin(&state, request: request, now: now) == nil)
    }

    @Test("a text for another field is held, not inserted")
    func otherFieldHeld() {
        let (request, state) = answered(id: "a", text: "hello", document: "field-a")
        #expect(DictationHandshake.delivery(request: request, state: state, document: "field-b", now: now) == .pending("hello"))
    }

    @Test("a text that waited too long is dropped")
    func expiredTextIgnored() {
        let (request, state) = answered(id: "a", text: "hello")
        let later = now.addingTimeInterval(DictationShared.textLifetime + 1)
        #expect(DictationHandshake.delivery(request: request, state: state, document: "field-a", now: later) == .nothing)
    }

    @Test("a text for a request the keyboard replaced is dropped")
    func supersededRequest() {
        var state = DictationState(phase: .listening, utterance: "first")
        DictationHandshake.finish(&state, id: "first", text: "hello", current: "second", now: now)
        #expect(state.text == nil)
        #expect(state.phase == .ready)
    }

    @Test("an old request does not start listening")
    func oldRequestIgnored() {
        var request = DictationRequest()
        DictationHandshake.request(&request, id: "a", document: nil, now: now)
        var state = DictationState(phase: .ready)
        let later = now.addingTimeInterval(DictationShared.requestLifetime + 1)
        #expect(DictationHandshake.begin(&state, request: request, now: later) == nil)
    }

    @Test("a failure reaches the keyboard that asked, and goes after a while")
    func failureDelivered() {
        var request = DictationRequest()
        DictationHandshake.request(&request, id: "a", document: "field-a", now: now)
        var state = DictationState(phase: .ready)
        DictationHandshake.fail(&state, id: "a", message: "No model", current: "a", now: now)
        #expect(DictationHandshake.delivery(request: request, state: state, document: "field-a", now: now) == .failure("No model"))
        let later = now.addingTimeInterval(DictationShared.textLifetime + 1)
        #expect(DictationHandshake.delivery(request: request, state: state, document: "field-a", now: later) == .nothing)
    }

    @Test("ending the session clears the running state")
    func endClears() {
        var state = DictationState(phase: .listening, aliveAt: now)
        DictationHandshake.end(&state)
        #expect(state.phase == .off)
        #expect(!DictationHandshake.isAlive(state, now: now))
    }

    @Test("a session whose heartbeat stopped counts as off")
    func staleHeartbeat() {
        let state = DictationState(phase: .listening, aliveAt: now)
        #expect(DictationHandshake.isAlive(state, now: now.addingTimeInterval(1)))
        #expect(!DictationHandshake.isAlive(state, now: now.addingTimeInterval(DictationShared.heartbeatLifetime + 1)))
    }

    @Test("the files round-trip, and a file from before sessions had an id still reads")
    func encoding() throws {
        let state = DictationState(seq: 3, phase: .ready, aliveAt: now, session: "s1", endsAt: now, reopenFor: "u1")
        #expect(try JSONDecoder().decode(DictationState.self, from: JSONEncoder().encode(state)) == state)
        let request = DictationRequest(seq: 2, id: "u2", stopFor: "u1", endSession: "s1")
        #expect(try JSONDecoder().decode(DictationRequest.self, from: JSONEncoder().encode(request)) == request)
        let old = try JSONDecoder().decode(DictationState.self, from: Data(#"{"seq":4,"phase":"ready"}"#.utf8))
        #expect(old.phase == .ready && old.session == nil && old.endsAt == nil && old.reopenFor == nil)
    }

    @Test("an End from the keyboard only ends the session it names")
    func endNamesSession() {
        var request = DictationRequest()
        #expect(!DictationHandshake.endRequested(request, session: "s1"))
        request.endSession = "s0"
        #expect(!DictationHandshake.endRequested(request, session: "s1"))
        #expect(!DictationHandshake.endRequested(request, session: nil))
        request.endSession = "s1"
        #expect(DictationHandshake.endRequested(request, session: "s1"))
    }

    @Test("the countdown shows only while the app waits")
    func countdownWhileWaiting() {
        var state = DictationState()
        DictationHandshake.open(&state, session: "s1")
        DictationHandshake.idle(&state, until: now)
        #expect(state.endsAt == nil)
        state.phase = .ready
        state.aliveAt = now
        DictationHandshake.idle(&state, until: now.addingTimeInterval(300))
        #expect(DictationHandshake.isWaiting(state, now: now))
        var request = DictationRequest()
        DictationHandshake.request(&request, id: "u1", document: nil, now: now)
        #expect(DictationHandshake.begin(&state, request: request, now: now) == "u1")
        #expect(state.endsAt == nil && !DictationHandshake.isWaiting(state, now: now))
        DictationHandshake.end(&state)
        #expect(state.session == nil && state.endsAt == nil)
    }

    @Test("an utterance the app couldn't record sends the keyboard to the app once, and isn't started again")
    func reopenOnce() {
        var request = DictationRequest()
        DictationHandshake.request(&request, id: "u1", document: "field-a", now: now)
        var state = DictationState(phase: .ready)
        #expect(DictationHandshake.begin(&state, request: request, now: now) == "u1")
        DictationHandshake.needsApp(&state, id: "u1")
        #expect(state.phase == .ready)
        #expect(DictationHandshake.delivery(request: request, state: state, document: "field-a", now: now) == .reopen)
        #expect(DictationHandshake.begin(&state, request: request, now: now) == nil)
        DictationHandshake.markDelivered(&request)
        #expect(DictationHandshake.delivery(request: request, state: state, document: "field-a", now: now) == .nothing)
    }
}

@Suite("Dictation shared files")
struct DictationFileTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("dictation-files-\(UUID().uuidString)", isDirectory: true)
    }

    @Test("an older write never replaces a newer one")
    func olderWriteDropped() throws {
        let dir = directory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = DictationFile<DictationState>(url: dir.appendingPathComponent("state.json"))
        #expect(file.write(DictationState(seq: 2, phase: .listening)))
        #expect(!file.write(DictationState(seq: 1, phase: .off)))
        #expect(!file.write(DictationState(seq: 2, phase: .off)))
        #expect(file.read()?.phase == .listening)
        #expect(file.write(DictationState(seq: 3, phase: .ready)))
        #expect(file.read()?.phase == .ready)
    }

    @Test("every update through the store gets a higher sequence number")
    func updatesCount() {
        let store = DictationStore(directory: directory())
        store.updateState { $0.phase = .ready }
        store.updateState { $0.phase = .listening }
        store.updateRequest { DictationHandshake.request(&$0, id: "a", document: nil, now: Date()) }
        #expect(store.readState().seq == 2)
        #expect(store.readState().phase == .listening)
        #expect(store.readRequest().seq == 1)
    }
}

private final class Calls: Sendable {
    private let names = OSAllocatedUnfairLock<[String]>(initialState: [])

    func add(_ name: String) { names.withLock { $0.append(name) } }
    func count(_ name: String) -> Int { names.withLock { $0.filter { $0 == name }.count } }
}

private struct LoggedAudioSession: RecordingAudioSessioning {
    let calls: Calls
    func activate() throws { calls.add("activate") }
    func deactivate(keepingPlayback: Bool) { calls.add("deactivate") }
}

@MainActor
private final class LoggedKeepAlive: DictationKeepAlive {
    let calls: Calls
    init(calls: Calls) { self.calls = calls }
    func start() throws { calls.add("keepAliveStart") }
    func stop() { calls.add("keepAliveStop") }
}

private actor SpokenUtterance: StreamingTranscriber {
    private var continuation: AsyncStream<StreamingEvent>.Continuation?
    private let spoken: String
    private let answersStop: Bool
    private(set) var stopCalls = 0
    private(set) var cancelCalls = 0

    init(spoken: String = "hello there", answersStop: Bool = true) {
        self.spoken = spoken
        self.answersStop = answersStop
    }

    func start(
        options: TranscriptionOptions,
        speakerLabeler: (any StreamingSpeakerLabeler)?,
        downloadProgress: (@Sendable (Double) -> Void)?
    ) async throws -> AsyncStream<StreamingEvent> {
        let (stream, continuation) = AsyncStream<StreamingEvent>.makeStream()
        self.continuation = continuation
        return stream
    }

    func stop() async {
        stopCalls += 1
        guard answersStop else { return }
        let segment = TranscriptSegment(id: 0, start: 0, end: 1, text: spoken)
        continuation?.yield(.finished(Transcript(segments: [segment], language: "en", modelName: "tiny")))
        continuation?.finish()
    }

    func cancel() async {
        cancelCalls += 1
        continuation?.finish()
    }

    func currentModel() async -> String? { nil }

    var isListening: Bool { continuation != nil }

    func say(_ text: String) {
        let segment = TranscriptSegment(id: 0, start: 0, end: 1, text: text)
        continuation?.yield(.finished(Transcript(segments: [segment], language: "en", modelName: "tiny")))
        continuation?.finish()
    }
}

private actor MicRefused: StreamingTranscriber {
    func start(
        options: TranscriptionOptions,
        speakerLabeler: (any StreamingSpeakerLabeler)?,
        downloadProgress: (@Sendable (Double) -> Void)?
    ) async throws -> AsyncStream<StreamingEvent> {
        throw StreamingCaptureFailed(text: "no mic")
    }

    func stop() async {}
    func cancel() async {}
    func currentModel() async -> String? { nil }
}

@Suite("Dictation session")
@MainActor
struct DictationSessionTests {
    @MainActor private struct Rig {
        let session = DictationSession()
        let calls = Calls()
        let store = DictationStore(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("dictation-test-\(UUID().uuidString)", isDirectory: true)
        )
    }

    private func makeRig(idle: Bool = false, takeInProgress: Bool = false) -> Rig {
        let rig = Rig()
        let session = rig.session
        session.store = rig.store
        session.audioSession = LoggedAudioSession(calls: rig.calls)
        session.keepAlive = LoggedKeepAlive(calls: rig.calls)
        session.requestMicrophonePermission = { true }
        session.modelIsInstalled = { _ in true }
        session.prewarm = { _ in }
        session.observesSignals = false
        session.observesAudioEvents = false
        session.runsHeartbeat = false
        session.announce = { _ in }
        session.isTakeInProgress = { takeInProgress }
        session.isInBackground = { false }
        session.saveText = { [calls = rig.calls] text, _ in calls.add("saved \(text)") }
        if idle {
            session.sleep = { _ in }
        } else {
            session.sleep = { _ in try await Task.sleep(for: .seconds(3600)) }
        }
        return rig
    }

    private func ask(_ rig: Rig, id: String) {
        rig.store.updateRequest { DictationHandshake.request(&$0, id: id, document: "field", now: Date()) }
    }

    @Test("an idle session ends and lets go of the microphone")
    func idleSessionEnds() async throws {
        let rig = makeRig(idle: true)
        await rig.session.open()
        try await pollUntil { rig.session.phase == .off }
        #expect(rig.calls.count("keepAliveStop") == 1)
        #expect(rig.calls.count("deactivate") == 1)
        #expect(rig.store.readState().phase == .off)
    }

    @Test("dictation does not start while a library take is recording, and the keyboard is told")
    func refusedDuringTake() async {
        let rig = makeRig(takeInProgress: true)
        ask(rig, id: "u1")
        await rig.session.open()
        #expect(rig.session.phase == .off)
        #expect(rig.session.notice != nil)
        #expect(rig.calls.count("keepAliveStart") == 0)
        #expect(rig.calls.count("activate") == 0)
        #expect(rig.store.readState().failureFor == "u1")
    }

    @Test("an utterance's text reaches the keyboard once, then the session goes back to waiting")
    func utteranceRoundTrip() async throws {
        let rig = makeRig()
        rig.session.makeStreamingSession = { SpokenUtterance() }
        rig.session.processText = { { $0.uppercased() } }
        ask(rig, id: "u1")
        await rig.session.open()
        try await pollUntil { rig.session.phase == .listening }
        rig.session.handle(.stop)
        try await pollUntil { rig.session.phase == .ready }

        var request = rig.store.readRequest()
        let state = rig.store.readState()
        #expect(DictationHandshake.delivery(request: request, state: state, document: "field", now: Date()) == .insert("HELLO THERE"))
        DictationHandshake.markDelivered(&request)
        #expect(DictationHandshake.delivery(request: request, state: state, document: "field", now: Date()) == .nothing)
        try await pollUntil { rig.calls.count("saved HELLO THERE") == 1 }
        await rig.session.endAndWait()
        #expect(rig.store.readState().phase == .off)
    }

    @Test("the utterance cap stops the capture and delivers what was heard")
    func capDeliversText() async throws {
        let rig = makeRig()
        let utterance = SpokenUtterance()
        rig.session.makeStreamingSession = { utterance }
        rig.session.utteranceLimit = .seconds(7)
        rig.session.sleep = { duration in
            if duration == .seconds(7) { return }
            try await Task.sleep(for: .seconds(3600))
        }
        ask(rig, id: "u1")
        await rig.session.open()
        try await pollUntil { rig.store.readState().textFor == "u1" }
        #expect(rig.store.readState().text == "hello there")
        #expect(await utterance.stopCalls == 1)
        try await pollUntil { rig.session.phase == .ready }
    }

    @Test("a decode that never answers is dropped with a message")
    func workingLimitFails() async throws {
        let rig = makeRig()
        let utterance = SpokenUtterance(answersStop: false)
        rig.session.makeStreamingSession = { utterance }
        rig.session.workingLimit = .seconds(8)
        rig.session.sleep = { duration in
            if duration == .seconds(8) { return }
            try await Task.sleep(for: .seconds(3600))
        }
        ask(rig, id: "u1")
        await rig.session.open()
        try await pollUntil { rig.session.phase == .listening }
        rig.session.handle(.stop)
        try await pollUntil { rig.store.readState().failureFor == "u1" }
        #expect(rig.session.phase == .ready)
        #expect(rig.session.notice != nil)
        #expect(await utterance.cancelCalls == 1)
    }

    @Test("ending the session mid-utterance still delivers what was heard")
    func endMidUtteranceDelivers() async throws {
        let rig = makeRig()
        let utterance = SpokenUtterance()
        rig.session.makeStreamingSession = { utterance }
        ask(rig, id: "u1")
        await rig.session.open()
        try await pollUntil { rig.session.phase == .listening }
        await rig.session.endAndWait()
        #expect(rig.session.phase == .off)
        #expect(rig.calls.count("keepAliveStop") == 1)
        try await pollUntil { rig.store.readState().textFor == "u1" }
        #expect(rig.store.readState().text == "hello there")
        #expect(rig.store.readState().phase == .off)
    }

    @Test("a result that arrives after the session gave up on it is ignored")
    func staleResultIgnored() async throws {
        let rig = makeRig()
        let utterance = SpokenUtterance(answersStop: false)
        rig.session.makeStreamingSession = { utterance }
        rig.session.workingLimit = .seconds(8)
        rig.session.sleep = { duration in
            if duration == .seconds(8) { return }
            try await Task.sleep(for: .seconds(3600))
        }
        ask(rig, id: "u1")
        await rig.session.open()
        try await pollUntil { rig.session.phase == .listening }
        await rig.session.endAndWait()
        try await pollUntil { rig.store.readState().failureFor == "u1" }
        await utterance.say("late words")
        for _ in 0..<20 { await Task.yield() }
        #expect(rig.store.readState().text == nil)
    }

    @Test("an ended session's late text leaves the next session's utterance running")
    func lateTextSparesNextUtterance() async throws {
        let rig = makeRig()
        let first = SpokenUtterance(answersStop: false)
        rig.session.makeStreamingSession = { first }
        ask(rig, id: "u1")
        await rig.session.open()
        while await !first.isListening { await Task.yield() }
        await rig.session.endAndWait()
        rig.session.makeStreamingSession = { SpokenUtterance() }
        ask(rig, id: "u2")
        await rig.session.open()
        #expect(rig.session.phase == .listening)
        await first.say("late words")
        for _ in 0..<20 { await Task.yield() }
        #expect(rig.session.phase == .listening)
        #expect(rig.store.readState().phase == .listening)
        try await pollUntil { rig.calls.count("saved late words") == 1 }
        rig.session.handle(.stop)
        try await pollUntil { rig.store.readState().textFor == "u2" }
        #expect(rig.store.readState().text == "hello there")
    }

    @Test("a stop written to the file ends the utterance")
    func stopFromFile() async throws {
        let rig = makeRig()
        rig.session.makeStreamingSession = { SpokenUtterance() }
        ask(rig, id: "u1")
        await rig.session.open()
        try await pollUntil { rig.session.phase == .listening }
        rig.store.updateRequest { $0.stopFor = "u1" }
        rig.session.checkStopRequest()
        try await pollUntil { rig.store.readState().textFor == "u1" }
    }

    @Test("an idle session tells the keyboard when it ends; an utterance stops the clock and restarts it")
    func idleCountdown() async throws {
        let rig = makeRig()
        rig.session.makeStreamingSession = { SpokenUtterance() }
        await rig.session.open()
        let first = try #require(rig.store.readState().endsAt)
        #expect(rig.session.endsAt == first)
        ask(rig, id: "u1")
        rig.session.handle(.start)
        #expect(rig.session.phase == .listening)
        #expect(rig.session.endsAt == nil && rig.store.readState().endsAt == nil)
        rig.session.handle(.stop)
        try await pollUntil { rig.session.phase == .ready }
        #expect(try #require(rig.store.readState().endsAt) >= first)
        await rig.session.endAndWait()
        #expect(rig.store.readState().endsAt == nil)
    }

    @Test("the keyboard's End key ends this session, not a later one")
    func endFromKeyboard() async throws {
        let rig = makeRig()
        await rig.session.open()
        rig.store.updateRequest { $0.endSession = "an older session" }
        rig.session.handle(.end)
        #expect(rig.session.phase == .ready)
        let session = rig.store.readState().session
        rig.store.updateRequest { $0.endSession = session }
        rig.session.checkEndRequest()
        try await pollUntil { rig.session.phase == .off }
        #expect(rig.calls.count("keepAliveStop") == 1)
        #expect(rig.store.readState().phase == .off)
    }

    @Test("a mic that won't start from the background sends the keyboard to Parola; in front it's a failure")
    func backgroundMicRefused() async throws {
        for background in [true, false] {
            let rig = makeRig()
            rig.session.makeStreamingSession = { MicRefused() }
            rig.session.isInBackground = { background }
            await rig.session.open()
            ask(rig, id: "u1")
            rig.session.handle(.start)
            try await pollUntil { rig.store.readState().reopenFor == "u1" || rig.store.readState().failureFor == "u1" }
            #expect((rig.store.readState().reopenFor == "u1") == background)
            #expect(rig.session.phase == .ready)
            await rig.session.endAndWait()
        }
    }
}
