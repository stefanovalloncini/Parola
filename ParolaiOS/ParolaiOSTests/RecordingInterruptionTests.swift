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
    func currentModel() async -> String? { nil }
}

private struct StubAudioSession: RecordingAudioSessioning {
    func activate() throws {}
    func deactivate(keepingPlayback: Bool) {}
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

        func delivered() async {
            let marker = Notification.Name("parola.test.marker.\(UUID().uuidString)")
            await withCheckedContinuation { continuation in
                nonisolated(unsafe) var token: (any NSObjectProtocol)?
                token = center.addObserver(forName: marker, object: nil, queue: .main) { _ in
                    if let token { center.removeObserver(token) }
                    continuation.resume()
                }
                center.post(name: marker, object: nil)
            }
        }

        func routeChange(_ reason: AVAudioSession.RouteChangeReason) {
            center.post(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [
                AVAudioSessionRouteChangeReasonKey: reason.rawValue
            ])
        }
    }

    private func makeRig() throws -> Rig {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-interruption-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let settings = UserSettings(defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!)
        let coordinator = TranscriptionCoordinator(library: LibraryStore(libraryURL: tmp), settings: settings)
        let session = SpySession()
        let center = NotificationCenter()
        coordinator.makeStreamingSession = { session }
        coordinator.requestMicrophonePermission = { true }
        coordinator.audioSession = StubAudioSession()
        coordinator.notificationCenter = center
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
        rig.interruption(.began)
        try await pollUntil { rig.coordinator.isPaused }

        rig.interruption(.ended)
        await rig.delivered()
        #expect(rig.coordinator.interruptionNote != nil)

        #expect(rig.coordinator.isPaused)
        #expect(rig.coordinator.isRecordingSessionActive)
        #expect(rig.session.calls.withLock { $0.stops + $0.cancels } == 0)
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
}
