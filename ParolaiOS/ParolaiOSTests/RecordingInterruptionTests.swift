import AVFoundation
import Foundation
import os
import Testing
@testable import Parola
import ParolaCore

private final class SpySession: StreamingTranscriber {
    struct Calls: Sendable {
        var pauses: [Bool] = []
        var restarts = 0
        var stops = 0
        var cancels = 0
        var starts = 0
    }

    let calls = OSAllocatedUnfairLock(initialState: Calls())
    private let holdsRestart = OSAllocatedUnfairLock(initialState: false)
    let refusedRestarts = OSAllocatedUnfairLock(initialState: 0)
    private let held = OSAllocatedUnfairLock<[CheckedContinuation<Void, Never>]>(initialState: [])

    func start(
        options: TranscriptionOptions,
        speakerLabeler: (any StreamingSpeakerLabeler)?,
        downloadProgress: (@Sendable (Double) -> Void)?
    ) async throws -> AsyncStream<StreamingEvent> {
        calls.withLock { $0.starts += 1 }
        return AsyncStream.makeStream(of: StreamingEvent.self).stream
    }

    func setPaused(_ paused: Bool) async { calls.withLock { $0.pauses.append(paused) } }
    func restartCapture() async throws {
        calls.withLock { $0.restarts += 1 }
        let refuses = refusedRestarts.withLock { left -> Bool in
            defer { left = max(0, left - 1) }
            return left > 0
        }
        if refuses { throw CocoaError(.featureUnsupported) }
        guard holdsRestart.withLock({ $0 }) else { return }
        await withCheckedContinuation { continuation in held.withLock { $0.append(continuation) } }
    }

    func holdNextRestart() { holdsRestart.withLock { $0 = true } }

    func releaseRestart() {
        holdsRestart.withLock { $0 = false }
        let waiting = held.withLock { list -> [CheckedContinuation<Void, Never>] in
            defer { list = [] }
            return list
        }
        for continuation in waiting { continuation.resume() }
    }
    func stop() async { calls.withLock { $0.stops += 1 } }
    func cancel() async { calls.withLock { $0.cancels += 1 } }
}

private struct StubAudioSession: RecordingAudioSessioning {
    func activate() throws {}
    func deactivate(keepingPlayback: Bool) {}
}

private extension RecordingActivityEvent {
    var content: RecordingActivityAttributes.ContentState {
        switch self {
        case .state(_, let state), .end(_, let state, _): state
        }
    }

    var take: Int {
        switch self {
        case .state(let take, _), .end(let take, _, _): take
        }
    }
}

@Suite("Recording interruptions")
@MainActor
struct RecordingInterruptionTests {
    private struct Rig {
        let coordinator: TranscriptionCoordinator
        let session: SpySession
        let center: NotificationCenter

        func interruption(_ type: AVAudioSession.InterruptionType, options: AVAudioSession.InterruptionOptions = []) {
            center.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [
                AVAudioSessionInterruptionTypeKey: type.rawValue,
                AVAudioSessionInterruptionOptionKey: options.rawValue
            ])
        }

        /// The coordinator observes on the main queue, so an operation queued after a post runs after its delivery.
        func delivered() async {
            await withCheckedContinuation { continuation in
                OperationQueue.main.addOperation { continuation.resume() }
            }
        }

        func routeChange(_ reason: AVAudioSession.RouteChangeReason) {
            center.post(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [
                AVAudioSessionRouteChangeReasonKey: reason.rawValue
            ])
        }
    }

    private func makeRig(activity: @escaping @MainActor (RecordingActivityEvent) -> Void = { _ in }) throws -> Rig {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-interruption-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let settings = UserSettings(defaults: temporaryDefaults())
        let coordinator = TranscriptionCoordinator(library: LibraryStore(libraryURL: tmp), settings: settings)
        let session = SpySession()
        let center = NotificationCenter()
        coordinator.makeStreamingSession = { session }
        coordinator.requestMicrophonePermission = { true }
        coordinator.audioSession = StubAudioSession()
        coordinator.notificationCenter = center
        coordinator.activityChanged = activity
        coordinator.startRecording()
        return Rig(coordinator: coordinator, session: session, center: center)
    }

    @Test("A call pauses the take and the end of it resumes the take", .timeLimit(.minutes(1)))
    func callPausesThenResumes() async throws {
        let rig = try makeRig()
        try await pollUntil { rig.session.calls.withLock { $0.starts } == 1 }

        rig.interruption(.began)
        try await pollUntil { rig.session.calls.withLock { $0.pauses } == [true] }
        #expect(rig.coordinator.isPaused)

        rig.interruption(.ended, options: .shouldResume)
        try await pollUntil { rig.session.calls.withLock { $0.pauses } == [true, false] }
        #expect(!rig.coordinator.isPaused)
        #expect(rig.session.calls.withLock { $0.restarts } == 1)
        #expect(rig.coordinator.isRecordingSessionActive)
    }

    @Test("An interruption that ends without resume leaves the take paused and says why", .timeLimit(.minutes(1)))
    func endWithoutResumeStaysPaused() async throws {
        let rig = try makeRig()
        var notices: [String] = []
        rig.coordinator.postTakeNotice = { notices.append($0) }
        rig.interruption(.began)
        try await pollUntil { rig.coordinator.isPaused }

        rig.interruption(.ended)
        await rig.delivered()
        #expect(rig.coordinator.interruptionNote != nil)
        #expect(notices == [rig.coordinator.interruptionNote])

        #expect(rig.coordinator.isPaused)
        #expect(rig.coordinator.isRecordingSessionActive)
        #expect(rig.session.calls.withLock { $0.stops + $0.cancels } == 0)
    }

    @Test("A microphone refused after a call is tried again, and one that keeps refusing says so", .timeLimit(.minutes(1)))
    func refusedResume() async throws {
        let rig = try makeRig()
        rig.coordinator.captureRestartWait = .zero
        var notices: [String] = []
        rig.coordinator.postTakeNotice = { notices.append($0) }
        try await pollUntil { rig.session.calls.withLock { $0.starts } == 1 }

        rig.session.refusedRestarts.withLock { $0 = 2 }
        rig.interruption(.began)
        rig.interruption(.ended, options: .shouldResume)
        try await pollUntil { rig.session.calls.withLock { $0.pauses } == [true, false] }
        #expect(!rig.coordinator.isPaused)
        #expect(notices.isEmpty)

        rig.session.refusedRestarts.withLock { $0 = .max }
        rig.interruption(.began)
        rig.interruption(.ended, options: .shouldResume)
        try await pollUntil { !notices.isEmpty }
        #expect(rig.coordinator.isPaused)
        #expect(notices == [rig.coordinator.interruptionNote])
        #expect(rig.coordinator.isRecordingSessionActive)
    }

    @Test("The notice of a pause is set as it begins and taken back by the resume or the stop", .timeLimit(.minutes(1)))
    func pauseNotice() async throws {
        let rig = try makeRig()
        var set: [Bool] = []
        rig.coordinator.setPauseNotice = { set.append($0 != nil) }
        try await pollUntil { rig.session.calls.withLock { $0.starts } == 1 }

        rig.interruption(.began)
        await rig.delivered()
        #expect(set == [true])
        rig.interruption(.ended, options: .shouldResume)
        await rig.delivered()
        #expect(set == [true, false])

        rig.interruption(.began)
        await rig.delivered()
        rig.coordinator.stopRecording()
        #expect(set == [true, false, true, false])
    }

    @Test("A take the user paused stays paused after an interruption", .timeLimit(.minutes(1)))
    func userPauseSurvivesInterruption() async throws {
        let rig = try makeRig()
        try await pollUntil { rig.session.calls.withLock { $0.starts } == 1 }
        rig.coordinator.setPaused(true)
        try await pollUntil { rig.session.calls.withLock { $0.pauses } == [true] }

        rig.interruption(.began)
        rig.interruption(.ended, options: .shouldResume)
        await rig.delivered()

        #expect(rig.coordinator.isPaused)
        #expect(rig.session.calls.withLock { $0.pauses } == [true])
        #expect(rig.coordinator.isRecordingSessionActive)
    }

    @Test("A pause during the resume stays paused", .timeLimit(.minutes(1)))
    func pauseDuringResumeSticks() async throws {
        let rig = try makeRig()
        try await pollUntil { rig.session.calls.withLock { $0.starts } == 1 }
        rig.interruption(.began)
        try await pollUntil { rig.session.calls.withLock { $0.pauses } == [true] }

        rig.session.holdNextRestart()
        rig.interruption(.ended, options: .shouldResume)
        try await pollUntil { rig.session.calls.withLock { $0.restarts } == 1 }
        rig.coordinator.setPaused(true)
        try await pollUntil { rig.session.calls.withLock { $0.pauses } == [true, true] }
        rig.session.releaseRestart()

        rig.coordinator.setPaused(false)
        try await pollUntil { rig.session.calls.withLock { $0.pauses.count } >= 3 }
        await rig.delivered()
        #expect(rig.session.calls.withLock { $0.pauses } == [true, true, false])
        #expect(rig.session.calls.withLock { $0.restarts } == 2, "the stopped engine was not restarted again")
    }

    @Test("A route change restarts capture once and keeps the one take", .timeLimit(.minutes(1)))
    func routeChangeRestartsOnce() async throws {
        let rig = try makeRig()
        try await pollUntil { rig.session.calls.withLock { $0.starts } == 1 }

        rig.routeChange(.newDeviceAvailable)
        try await pollUntil { rig.session.calls.withLock { $0.restarts } == 1 }
        rig.routeChange(.categoryChange)
        await rig.delivered()
        #expect(rig.session.calls.withLock { $0.restarts } == 1)

        rig.center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        try await pollUntil { rig.session.calls.withLock { $0.restarts } == 2 }
        #expect(rig.session.calls.withLock { $0.starts } == 1)
        #expect(!rig.coordinator.isPaused)
        #expect(rig.coordinator.isRecordingSessionActive)
    }

    @Test("A microphone that refuses twice after a route change is tried again, and one that keeps refusing pauses the take", .timeLimit(.minutes(1)))
    func refusedRestarts() async throws {
        let rig = try makeRig()
        rig.coordinator.captureRestartWait = .zero
        var notices: [String] = []
        rig.coordinator.postTakeNotice = { notices.append($0) }
        try await pollUntil { rig.session.calls.withLock { $0.starts } == 1 }

        rig.session.refusedRestarts.withLock { $0 = 2 }
        rig.routeChange(.oldDeviceUnavailable)
        try await pollUntil { rig.session.calls.withLock { $0.restarts } == 3 }
        await rig.delivered()
        #expect(!rig.coordinator.isPaused)
        #expect(notices.isEmpty)

        rig.session.refusedRestarts.withLock { $0 = .max }
        rig.routeChange(.newDeviceAvailable)
        try await pollUntil { rig.coordinator.isPaused }
        #expect(notices.count == 1)
        #expect(rig.coordinator.interruptionNote == notices.first)
        #expect(rig.coordinator.isRecordingSessionActive)
        #expect(rig.session.calls.withLock { $0.stops } == 0)

        rig.session.refusedRestarts.withLock { $0 = 0 }
        rig.coordinator.setPaused(false)
        try await pollUntil { rig.session.calls.withLock { $0.pauses } == [true, false] }
        #expect(rig.coordinator.interruptionNote == nil)
    }

    @Test("The Lock Screen activity follows start, pause, resume and stop, and Stop twice saves once", .timeLimit(.minutes(1)))
    func activityFollowsTheTake() async throws {
        var events: [RecordingActivityEvent] = []
        let rig = try makeRig { events.append($0) }
        #expect(events.first?.content.phase == .starting)
        try await pollUntil { events.count == 2 }
        #expect(events[1].content.phase == .recording)
        #expect(events.allSatisfy { $0.take == 1 })

        rig.coordinator.setPaused(true)
        try await pollUntil { events.count == 3 }
        #expect(events[2].content.phase == .paused)

        rig.coordinator.setPaused(false)
        try await pollUntil { events.count == 4 }
        #expect(events[3].content.phase == .recording)

        var text = ""
        let waiting = Task { text = await rig.coordinator.stopAndWaitForText() }
        rig.coordinator.stopRecording()
        try await pollUntil { rig.session.calls.withLock { $0.stops } == 1 }
        #expect(events[4].content.phase == .saving)

        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hi.")], language: "en", modelName: "base"
        )
        rig.coordinator.handleStreamingEvent(.finished(transcript), generation: 1)
        await waiting.value
        guard case .end(1, let final, let immediately) = events[5] else {
            Issue.record("the take did not end its activity")
            return
        }
        #expect(final.phase == .saved)
        #expect(!immediately)
        #expect(text == "Hi.")
        #expect(rig.session.calls.withLock { $0.stops } == 1)
    }

    @Test("A discarded take ends its activity at once")
    func discardEndsAtOnce() async throws {
        var events: [RecordingActivityEvent] = []
        let rig = try makeRig { events.append($0) }
        rig.coordinator.cancelRecording()
        guard case .end(_, let final, let immediately)? = events.last else {
            Issue.record("the cancelled take did not end its activity")
            return
        }
        #expect(final.phase == .stopped)
        #expect(immediately)
    }

    @Test("The activity state comes from the take's stage")
    func activityPlan() {
        let now = Date(timeIntervalSince1970: 1_000)
        let starting = RecordingActivityPlan.state(stage: .starting, isPaused: false, elapsed: 0, note: nil, now: now)
        #expect(starting.phase == .starting)

        let recording = RecordingActivityPlan.state(stage: .recording, isPaused: false, elapsed: 30, note: "x", now: now)
        #expect(recording.phase == .recording)
        #expect(recording.timerStart == now.addingTimeInterval(-30))
        #expect(recording.note == nil)

        let paused = RecordingActivityPlan.state(stage: .recording, isPaused: true, elapsed: 30, note: "Call", now: now)
        #expect(paused.phase == .paused)
        #expect(paused.note == "Call")

        #expect(RecordingActivityPlan.state(stage: .saving, isPaused: false, elapsed: 30, note: nil, now: now).phase == .saving)
        #expect(RecordingActivityPlan.final(outcome: .stopped, elapsed: 5, now: now).state.phase == .stopped)
        #expect(RecordingActivityPlan.final(outcome: .saved, elapsed: 5, now: now).immediately == false)
    }
}

@MainActor
private final class FakeHandle: RecordingActivityHandle {
    let id: String
    var updates = 0
    var ended: Bool?

    init(id: String) { self.id = id }

    func update(_ state: RecordingActivityPlan.State) async { updates += 1 }
    func end(_ state: RecordingActivityPlan.State, immediately: Bool) async { ended = immediately }
}

@MainActor
private final class FakeBackend: RecordingActivityBackend {
    var isEnabled = true
    var handles: [FakeHandle] = []
    var stale: [FakeHandle] = []
    var published: [RecordingShared.Snapshot] = []

    func request(_ state: RecordingActivityPlan.State) throws -> any RecordingActivityHandle {
        let handle = FakeHandle(id: "live-\(handles.count)")
        handles.append(handle)
        return handle
    }

    func running() -> [any RecordingActivityHandle] { stale + handles.filter { $0.ended == nil } }
    func publish(_ snapshot: RecordingShared.Snapshot) { published.append(snapshot) }
}

@Suite("Recording activity owner")
@MainActor
struct RecordingActivityOwnerTests {
    private func state(_ phase: RecordingActivityAttributes.ContentState.Phase) -> RecordingActivityAttributes.ContentState {
        .init(phase: phase, timerStart: .now, elapsed: 0, note: nil)
    }

    @Test("An old take's end leaves the new take's activity alone", .timeLimit(.minutes(1)))
    func oldTakeEndIsIgnored() async throws {
        let backend = FakeBackend()
        let owner = RecordingActivityOwner(backend: backend)
        owner.handle(.state(take: 1, state(.recording)))
        owner.handle(.state(take: 2, state(.starting)))
        owner.handle(.end(take: 1, state(.saved), immediately: false))
        owner.handle(.state(take: 2, state(.recording)))

        try await pollUntil { backend.handles[0].ended == true && backend.handles[1].updates == 1 }
        #expect(backend.handles.count == 2)
        #expect(backend.handles[1].ended == nil)
        #expect(backend.published.last?.isRecording == true)

        owner.handle(.end(take: 2, state(.saved), immediately: false))
        try await pollUntil { backend.handles[1].ended == false }
        #expect(backend.published.last == .idle)
    }

    @Test("Activities left by a dead take are ended when nothing is recording", .timeLimit(.minutes(1)))
    func staleActivitiesEnd() async throws {
        let backend = FakeBackend()
        backend.stale = [FakeHandle(id: "old-1"), FakeHandle(id: "old-2")]
        let owner = RecordingActivityOwner(backend: backend)
        owner.endStale()
        try await pollUntil { backend.stale.allSatisfy { $0.ended == true } }
        #expect(backend.published == [.idle])
    }

    @Test("Activities off still tracks the take and never asks twice")
    func disabledActivities() {
        let backend = FakeBackend()
        backend.isEnabled = false
        let owner = RecordingActivityOwner(backend: backend)
        owner.handle(.state(take: 1, state(.starting)))
        owner.handle(.state(take: 1, state(.recording)))
        #expect(backend.handles.isEmpty)
        #expect(backend.published.last?.isRecording == true)
    }
}
