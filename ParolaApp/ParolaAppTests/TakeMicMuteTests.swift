import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// A microphone whose audio goes through the mute it is handed as the model makes it, as a real one's does: its start hears one buffer and its stop one more, each kept as it came through; a held stop waits for `letGo()`.
private actor HearingCapture: LiveAudioSource {
    nonisolated let levelMeter = LevelMeter()
    private let file: URL
    private nonisolated let mute = OSAllocatedUnfairLock<CaptureMute?>(initialState: nil)
    private var holdsStop: Bool
    private var heldStop: CheckedContinuation<Void, Never>?
    private(set) var first: [Float]?
    private(set) var last: [Float]?

    init(file: URL, holdsStop: Bool = false) {
        self.file = file
        self.holdsStop = holdsStop
    }

    nonisolated func handed(_ mute: CaptureMute) -> HearingCapture {
        self.mute.withLock { $0 = mute }
        return self
    }

    func start() async throws {
        first = hear()
        levelMeter.record(0.5)
    }

    func prepare() async throws -> URL {
        if holdsStop { await withCheckedContinuation { heldStop = $0 } }
        last = hear()
        return file
    }

    func cancel() async { try? FileManager.default.removeItem(at: file) }
    func inFlightURL() async -> URL? { file }

    var isStopping: Bool { heldStop != nil }

    func letGo() {
        holdsStop = false
        heldStop?.resume()
        heldStop = nil
    }

    func hear() -> [Float] {
        let buffer = [Float](repeating: 0.5, count: 160)
        guard let mute = mute.withLock({ $0 }) else { return buffer }
        return mute.silenced(buffer, startingAt: .now)
    }
}

@MainActor
@Suite("Take microphone mute")
struct TakeMicMuteTests {
    private func hearingCapture(_ model: AppModel, _ label: String, holdsStop: Bool = false) throws -> HearingCapture {
        try FileManager.default.createDirectory(at: model.inflightRecordingsURL, withIntermediateDirectories: true)
        let file = try makeTakeWAV(label, seconds: 1, in: model.inflightRecordingsURL, prefix: "parola-mic")
        return HearingCapture(file: file, holdsStop: holdsStop)
    }

    private func startTake(_ model: AppModel, on capture: HearingCapture) async throws {
        model.settings.useStreaming = false
        model.takeCaptureOverride = { [unowned model] _ in capture.handed(model.takeCaptureMute) }
        model.startRecording(source: .microphone)
        let capturing = await waitUntil { model.recording?.state == .recording && model.liveSource != nil }
        guard capturing else { throw FixtureTakeDidNotStart() }
    }

    @Test("a mute lasts through a pause and its resume, a paused take mutes too, and the take's end lets it go")
    func muteAcrossPauseResumeAndEnd() async throws {
        let model = makeRecordingModel("mute-pause")
        try await startMeteredTake(model)
        #expect(!model.takeMicMuted, "a take starts unmuted")

        #expect(model.setTakeMicMuted(true))
        #expect(model.takeCaptureMute.isHeld)
        #expect(model.pauseTake())
        #expect(model.takeMicMuted)
        #expect(model.resumeTake())
        #expect(model.takeMicMuted, "a mute stays on across the pause")
        #expect(model.takeCaptureMute.isHeld)

        model.setTakeMicMuted(false)
        #expect(model.pauseTake())
        #expect(model.setTakeMicMuted(true), "a paused take can be muted")
        #expect(model.resumeTake())
        #expect(model.takeMicMuted, "and stays muted on resume")

        await model.discardTake()
        await waitUntil { !model.recordingActive }
        #expect(!model.takeMicMuted, "the take's end unmutes")
        #expect(!model.takeCaptureMute.isHeld)

        try await startMeteredTake(model)
        #expect(!model.takeMicMuted)
        #expect(!model.takeCaptureMute.isHeld)
        await model.discardTake()
    }

    @Test("Stop unmutes a muted take's control at once, and lets its mute go once the microphone has stopped")
    func stopUnmutes() async throws {
        let model = makeRecordingModel("mute-stop")
        model.settings.recordingStopAction = .saveAudioOnly
        try await startMeteredTake(model)
        model.setTakeMicMuted(true)

        model.stopRecordingAndTranscribe()

        #expect(!model.takeMicMuted)
        #expect(model.takeCaptureMute.isHeld, "the microphone runs on until the stop reaches it")
        await waitUntil { !model.recordingActive }
        #expect(!model.takeCaptureMute.isHeld)
    }

    @Test("what a muted microphone hears between Stop and its own stop stays silent")
    func stopKeepsTheEndMuted() async throws {
        let model = makeRecordingModel("mute-stop-end")
        model.settings.recordingStopAction = .saveAudioOnly
        let mic = try hearingCapture(model, "mute-stop-end")
        try await startTake(model, on: mic)
        #expect(model.setTakeMicMuted(true))

        model.stopRecordingAndTranscribe()
        await waitUntil { !model.recordingActive }

        let end = try #require(await mic.last)
        #expect(end.allSatisfy { $0 == 0 }, "said after Stop, before the microphone stopped")
        #expect(!model.takeCaptureMute.isHeld)
    }

    @Test("a meeting's microphone track stays muted from Stop until it has stopped")
    func stopKeepsTheMeetingMicMuted() async throws {
        let model = makeRecordingModel("mute-stop-meeting")
        model.settings.recordingStopAction = .saveAudioOnly
        let mic = try hearingCapture(model, "mute-stop-meeting-mic")
        model.micTrackCaptureOverride = { [unowned model] in mic.handed(model.takeCaptureMute) }
        let macFile = try armMeteredTake(model, source: .systemAudio)
        defer { try? FileManager.default.removeItem(at: macFile) }
        let micUp = await waitUntil(timeoutMs: 10_000) { model.takeMicTrackState == .recording && model.recording?.state == .recording }
        #expect(micUp)
        #expect(model.setTakeMicMuted(true))

        model.stopRecordingAndTranscribe()
        await waitUntil { !model.recordingActive }

        let end = try #require(await mic.last)
        #expect(end.allSatisfy { $0 == 0 }, "said after Stop, before your track stopped")
        #expect(!model.takeCaptureMute.isHeld)
    }

    @Test("a quit's Stop and Save keeps a muted take's end silent too")
    func quitKeepsTheEndMuted() async throws {
        let model = makeRecordingModel("mute-quit-end")
        let mic = try hearingCapture(model, "mute-quit-end")
        try await startTake(model, on: mic)
        #expect(model.setTakeMicMuted(true))

        await model.stopAndSaveTakeForQuit()

        let end = try #require(await mic.last)
        #expect(end.allSatisfy { $0 == 0 })
        #expect(!model.takeMicMuted)
        #expect(!model.takeCaptureMute.isHeld)
    }

    @Test("the take after a muted Stop starts unmuted: its first buffers come through")
    func nextTakeStartsUnmuted() async throws {
        let model = makeRecordingModel("mute-next-take")
        model.settings.recordingStopAction = .saveAudioOnly
        try await startTake(model, on: try hearingCapture(model, "mute-next-first"))
        #expect(model.setTakeMicMuted(true))
        model.stopRecordingAndTranscribe()
        await waitUntil { !model.recordingActive }

        let next = try hearingCapture(model, "mute-next-second")
        try await startTake(model, on: next)

        #expect(!model.takeMicMuted)
        #expect(!model.takeCaptureMute.isHeld)
        let heard = try #require(await next.first)
        #expect(heard.allSatisfy { $0 > 0 })
        await model.discardTake()
    }

    @Test("a take started while a muted one still stops starts unmuted, and the stopping take's microphone stays muted until it has stopped")
    func takeStartedWhileOneStops() async throws {
        let model = makeRecordingModel("mute-let-go")
        model.settings.recordingStopAction = .saveAudioOnly
        let old = try hearingCapture(model, "mute-let-go-old", holdsStop: true)
        try await startTake(model, on: old)
        #expect(model.setTakeMicMuted(true))
        model.stopRecordingAndTranscribe()
        let stopping = await waitUntil { await old.isStopping }
        #expect(stopping)
        model.cancelCurrentWork()
        #expect(model.canStartTake(.microphone), "Cancel lets the stopping take finish alone")

        let next = try hearingCapture(model, "mute-let-go-new")
        try await startTake(model, on: next)
        #expect(!model.takeMicMuted, "a new take starts unmuted")
        let heard = try #require(await next.first)
        #expect(heard.allSatisfy { $0 > 0 }, "the stopping take's mute never reaches the new take")

        await old.letGo()
        await model.settleTakeWork(within: .seconds(10))

        let end = try #require(await old.last)
        #expect(end.allSatisfy { $0 == 0 }, "said after Stop, before the old microphone stopped, while the new take ran")
        let later = await next.hear()
        #expect(later.allSatisfy { $0 > 0 }, "the old take's stop leaves the new take unmuted")
        #expect(!model.takeMicMuted)
        await model.discardTake()
    }

    @Test("a stop that outlives its take leaves the new take's mute alone")
    func oldStopLeavesTheNewMuteAlone() async throws {
        let model = makeRecordingModel("mute-let-go-new-mute")
        model.settings.recordingStopAction = .saveAudioOnly
        let old = try hearingCapture(model, "mute-let-go-new-mute-old", holdsStop: true)
        try await startTake(model, on: old)
        #expect(model.setTakeMicMuted(true))
        model.stopRecordingAndTranscribe()
        let stopping = await waitUntil { await old.isStopping }
        #expect(stopping)
        model.cancelCurrentWork()
        #expect(model.canStartTake(.microphone), "Cancel lets the stopping take finish alone")

        let next = try hearingCapture(model, "mute-let-go-new-mute-new")
        try await startTake(model, on: next)
        let heard = try #require(await next.first)
        #expect(heard.allSatisfy { $0 > 0 }, "the stopping take's mute never reaches the new take")
        #expect(model.setTakeMicMuted(true))

        await old.letGo()
        await model.settleTakeWork(within: .seconds(10))

        #expect(model.takeMicMuted)
        #expect(model.takeCaptureMute.isHeld, "the old take's stop must not end the new take's mute")
        await model.discardTake()
    }

    @Test("a meeting with no microphone track offers no mute; one that records your microphone does, and draws your lane flat")
    func meetingMicDecidesTheMute() async throws {
        let plain = makeRecordingModel("mute-no-mic")
        plain.settings.meetingRecordsMicrophone = false
        try await startMeteredTake(plain, source: .systemAudio)
        #expect(!plain.takeHasMicrophone)
        #expect(!plain.setTakeMicMuted(true))
        #expect(!plain.takeCaptureMute.isHeld)
        let pill = RecordingPillFace.controls(revealed: true, capturing: true, liveTranscript: false, hasMic: plain.takeHasMicrophone, muted: false)
        #expect(pill == [.marker, .pause, .stop], "no mic button without a microphone")
        await plain.discardTake()

        let model = makeRecordingModel("mute-meeting")
        try FileManager.default.createDirectory(at: model.inflightRecordingsURL, withIntermediateDirectories: true)
        let micFile = try makeTakeWAV("mute-meeting-mic", in: model.inflightRecordingsURL, prefix: "parola-mic")
        let mic = DeletingCapture(file: micFile)
        model.micTrackCaptureOverride = { mic }
        let macFile = try armMeteredTake(model, source: .systemAudio)
        defer { try? FileManager.default.removeItem(at: macFile) }
        let micUp = await waitUntil(timeoutMs: 10_000) { model.takeMicTrackState == .recording && model.recording?.state == .recording }
        #expect(micUp)
        #expect(model.takeHasMicrophone)

        #expect(model.setTakeMicMuted(true))
        let mac = try #require(model.recordingLevelMeter)
        let ticks = model.takeLevelTick
        for _ in 0..<40 {
            mac.record(0.6)
            mic.levelMeter.record(0.8)
            if model.takeLevelTick > ticks + 2 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(model.takeLevelTick > ticks + 2)
        #expect(model.takeMicLevels?.recent(1) == [0], "a muted microphone draws flat")
        #expect((model.takeLevels?.recent(1).first ?? 0) > 0, "the Mac audio goes on")
        await model.discardTake()
        await waitUntil { !model.recordingActive }
    }

    @Test("the silence warning is not raised by a mute, and the same silence warns once the microphone is back")
    func muteNeverWarnsOfSilence() async throws {
        let model = makeRecordingModel("mute-silence")
        model.silenceRule = AppModel.SilenceRule(microphone: 0.5, macAudioBeforeSound: 0.5, macAudioAfterSound: 60)
        try await startMeteredTake(model)
        model.setTakeMicMuted(true)

        await settle(for: .seconds(3))
        #expect(!model.recordingIsSilent, "a muted microphone is quiet by choice")

        model.setTakeMicMuted(false)
        let warned = await waitUntil(timeoutMs: 15_000) { model.recordingIsSilent }
        #expect(warned)
        await model.discardTake()
    }

    @Test("a muted meeting's silence counts the Mac audio alone")
    func mutedMeetingSilenceSaysMacOnly() {
        let both = StageFacts.silenceWarning(source: .systemAudio, micTrack: .recording)
        let macOnly = StageFacts.silenceWarning(source: .systemAudio, micTrack: nil)
        #expect(both != macOnly)
        #expect(macOnly == "No sound from your Mac — check that audio is playing.")
    }

    @Test("the menu bar item offers Mute only for a take with a microphone, shows the slashed mic and says so")
    func statusItemMute() {
        var take = RecordingSession(takeID: 1, source: .microphone, category: .transcription, title: "Take", isStreaming: false, arming: .startingCapture)
        take.markCapturing(at: Date())

        let none = RecordingStatusItem.face(for: take, now: Date())
        #expect(!none.controls.map(\.title).contains("Mute Microphone"))
        let open = RecordingStatusItem.face(for: take, now: Date(), micMuted: false)
        #expect(open.controls.map(\.title) == ["Stop Recording", "Pause", "Add Marker", "Mute Microphone", "Discard…", "Show Recording"])
        #expect(!open.micMuted)
        let muted = RecordingStatusItem.face(for: take, now: Date(), micMuted: true)
        #expect(muted.controls.map(\.title).contains("Unmute Microphone"))
        #expect(muted.micMuted)
        #expect(muted.spoken.contains("Microphone muted"))
    }

    @Test("VoiceOver hears a mute and an unmute, and nothing when the take's end unmutes it")
    func announcesTheMute() {
        let open = TakeAnnouncer.Moment(takeID: 1, take: .recording)
        var muted = open
        muted.micMuted = true
        var ending = open
        ending.take = .windingDown

        #expect(TakeAnnouncer.lines(from: open, to: muted).map(\.text) == ["Microphone muted"])
        #expect(TakeAnnouncer.lines(from: muted, to: open).map(\.text) == ["Microphone unmuted"])
        #expect(TakeAnnouncer.lines(from: muted, to: ending).isEmpty)
    }

    @Test("the You lane and the live transcript panel say the microphone is muted")
    func mutedNotes() {
        #expect(StageBand.lostMicNote(.recording, muted: true) == "Microphone muted")
        #expect(StageBand.lostMicNote(.stopped, muted: true) == "Microphone stopped", "a lost microphone says why first")
        #expect(StageBand.lostMicNote(.recording) == nil)

        var take = RecordingSession(takeID: 1, source: .microphone, category: .transcription, title: "Take", isStreaming: true, arming: .startingCapture)
        take.markCapturing(at: Date())
        #expect(LiveTranscriptPanelView.footerNote(for: take, micMuted: true) == .micMuted)
        #expect(LiveTranscriptPanelView.footerNote(for: take, micMuted: false) == nil)
        take.finish(at: Date())
        #expect(LiveTranscriptPanelView.footerNote(for: take, micMuted: true) == .finishing)
    }
}
