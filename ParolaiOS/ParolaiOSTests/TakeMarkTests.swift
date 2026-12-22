import Foundation
import os
import Testing
@testable import Parola
import ParolaCore

private final class CallLog: Sendable {
    private let entries = OSAllocatedUnfairLock<[String]>(initialState: [])

    func add(_ entry: String) { entries.withLock { $0.append(entry) } }
    var all: [String] { entries.withLock { $0 } }
}

private final class Gate: Sendable {
    private struct State {
        var open = false
        var waiting: CheckedContinuation<Void, Never>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state -> Bool in
                if state.open { return true }
                state.waiting = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let waiting = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.open = true
            defer { state.waiting = nil }
            return state.waiting
        }
        waiting?.resume()
    }
}

private final class MeteredSession: StreamingTranscriber {
    let meter = LevelMeter()
    let backlog = LiveBacklog()
    private let audio = FileManager.default.temporaryDirectory.appendingPathComponent("parola-take-marks-\(UUID().uuidString).wav")
    let starts = OSAllocatedUnfairLock(initialState: 0)
    let log: CallLog

    init(log: CallLog) { self.log = log }

    var levelMeter: LevelMeter { meter }

    func start(
        options: TranscriptionOptions,
        speakerLabeler: (any StreamingSpeakerLabeler)?,
        downloadProgress: (@Sendable (Double) -> Void)?
    ) async throws -> AsyncStream<StreamingEvent> {
        starts.withLock { $0 += 1 }
        log.add("start")
        return AsyncStream.makeStream(of: StreamingEvent.self).stream
    }

    func stop() async {}
    func cancel() async {}
    func currentModel() async -> String? { nil }
    func recordingAudioURL() async -> URL? { audio }
}

private struct QuietAudioSession: RecordingAudioSessioning {
    let log: CallLog

    func activate() throws { log.add("activate") }
    func deactivate(keepingPlayback: Bool) {}
}

@Suite("Take marks")
@MainActor
struct TakeMarkTests {
    private struct Rig {
        let coordinator: TranscriptionCoordinator
        let session: MeteredSession
        let library: LibraryStore
        let log: CallLog
    }

    private func makeRig(
        heardSeconds: Double = 10, waitsForStart: Bool = true, endLiveCaptions: (@MainActor (CallLog) async -> Void)? = nil
    ) async throws -> Rig {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-take-marks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let library = LibraryStore(libraryURL: folder)
        let settings = UserSettings(defaults: temporaryDefaults())
        let coordinator = TranscriptionCoordinator(library: library, settings: settings)
        let log = CallLog()
        let session = MeteredSession(log: log)
        session.meter.record(0.5)
        session.backlog.heard(Int(heardSeconds * 16_000))
        coordinator.makeStreamingSession = { session }
        coordinator.requestMicrophonePermission = { true }
        coordinator.audioSession = QuietAudioSession(log: log)
        if let hook = endLiveCaptions {
            coordinator.endLiveCaptions = { @MainActor in await hook(log) }
        }
        coordinator.startRecording()
        if waitsForStart { try await pollUntil { session.starts.withLock { $0 } == 1 } }
        return Rig(coordinator: coordinator, session: session, library: library, log: log)
    }

    @Test("A mark in a paused stretch lands where the take's clock stopped", .timeLimit(.minutes(1)))
    func markSkipsPause() async throws {
        let rig = try await makeRig()
        rig.coordinator.setPaused(true)

        #expect(rig.coordinator.markMoment(at: .now + .seconds(5)))
        let mark = try #require(rig.coordinator.takeMarkers.first)
        #expect(abs(mark - 10) < 0.5)
    }

    @Test("A take's marks pick the saved entry's lines", .timeLimit(.minutes(1)))
    func marksSurviveTheSave() async throws {
        let rig = try await makeRig()
        var saved: LibraryEntry?
        rig.coordinator.onComplete = { saved = $0 }
        #expect(rig.coordinator.markMoment())
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 5, text: "First."),
                TranscriptSegment(id: 1, start: 5, end: 20, text: "Second.")
            ],
            language: "en", modelName: "base"
        )

        rig.coordinator.stopRecording()
        rig.coordinator.handleStreamingEvent(.finished(transcript), generation: 1)
        try await pollUntil { saved != nil }

        let entry = try #require(saved)
        #expect(entry.manifest.takeMarkers?.count == 1)
        #expect(entry.manifest.favoriteSegments == [1])
    }

    @Test("A line half typed at Stop reaches the entry, with what is typed while the take is saved", .timeLimit(.minutes(1)))
    func halfTypedNoteSurvivesStop() async throws {
        let rig = try await makeRig()
        var saved: LibraryEntry?
        rig.coordinator.onComplete = { saved = $0 }
        let line = UUID()
        rig.coordinator.notes.write(line, text: "Call Ma")

        rig.coordinator.stopRecording()
        rig.coordinator.handleStreamingEvent(.finished(Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 5, text: "First.")], language: "en", modelName: "base"
        )), generation: 1)
        rig.coordinator.notes.write(line, text: "Call Marta")
        try await pollUntil { saved != nil }

        let id = try #require(saved?.id)
        let notes = try await rig.library.load(id).entry.takeNotes
        #expect(notes.map(\.text) == ["Call Marta"])
        let time = try #require(notes.first?.time)
        #expect(abs(time - 10) < 1)
    }

    @Test("Lines that could not follow a take into its entry are told apart, so their copy on disk stays", .timeLimit(.minutes(1)))
    func linesThatDidNotLand() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-take-marks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let draft = NotesDraft(library: LibraryStore(libraryURL: folder))
        draft.write(UUID(), text: "Call Marta")

        let landed = await draft.landed(in: "no such entry")

        #expect(!landed)
    }

    @Test("A take ends the Live Captions before it opens the microphone", .timeLimit(.minutes(1)))
    func takeEndsCaptionsFirst() async throws {
        let ended = OSAllocatedUnfairLock(initialState: 0)
        let rig = try await makeRig { log in
            ended.withLock { $0 += 1 }
            log.add("captions")
        }

        #expect(ended.withLock { $0 } == 1)
        #expect(rig.log.all == ["captions", "activate", "start"])
    }

    @Test("A Stop during the captions teardown ends the take and never opens the microphone", .timeLimit(.minutes(1)))
    func stopDuringTeardown() async throws {
        let gate = Gate()
        let rig = try await makeRig(waitsForStart: false) { _ in await gate.wait() }
        let starting = rig.coordinator.streamingTask

        #expect(await rig.coordinator.stopAndWaitForText() == "")
        #expect(rig.coordinator.phase == .idle)
        #expect(!rig.coordinator.hasTake)

        gate.open()
        await starting?.value
        #expect(rig.session.starts.withLock { $0 } == 0)
        #expect(!rig.log.all.contains("activate"))
    }
}
