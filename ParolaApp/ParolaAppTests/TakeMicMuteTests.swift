import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Take microphone mute")
struct TakeMicMuteTests {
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

    @Test("Stop unmutes a muted take as it starts to finish")
    func stopUnmutes() async throws {
        let model = makeRecordingModel("mute-stop")
        model.settings.recordingStopAction = .saveAudioOnly
        try await startMeteredTake(model)
        model.setTakeMicMuted(true)

        model.stopRecordingAndTranscribe()

        #expect(!model.takeMicMuted)
        #expect(!model.takeCaptureMute.isHeld)
        await waitUntil { !model.recordingActive }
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
