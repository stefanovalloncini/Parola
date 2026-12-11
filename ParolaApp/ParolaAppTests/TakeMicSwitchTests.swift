import AppKit
import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// A capture that meters as it starts and answers each switch with the next scripted outcome; one that stops tells its end,
/// as a real capture does. While held, a switch waits for `releaseSwitch()` before it answers.
actor SwitchingCapture: LiveAudioSource {
    nonisolated let levelMeter = LevelMeter()
    let file: URL
    private var outcomes: [MicSwitchOutcome]
    private(set) var asked: [String?] = []
    private(set) var cancelled = false
    private var endHandler: (@Sendable () -> Void)?
    private var holds = false
    private var held: CheckedContinuation<Void, Never>?

    init(file: URL, outcomes: [MicSwitchOutcome] = []) {
        self.file = file
        self.outcomes = outcomes
    }

    func start() async throws { levelMeter.record(0.5) }
    func prepare() async throws -> URL { file }
    func cancel() async { cancelled = true }
    func inFlightURL() async -> URL? { file }
    func whenCaptureEnds(_ handler: @escaping @Sendable () -> Void) async { endHandler = handler }

    func holdSwitches() { holds = true }

    func releaseSwitch() {
        holds = false
        held?.resume()
        held = nil
    }

    func switchInput(to deviceUID: String?) async -> MicSwitchOutcome {
        asked.append(deviceUID)
        if holds { await withCheckedContinuation { held = $0 } }
        let outcome = outcomes.isEmpty ? .switched(to: deviceUID) : outcomes.removeFirst()
        if outcome == .stopped { endHandler?() }
        return outcome
    }
}

@MainActor
@Suite("Take microphone switch")
struct TakeMicSwitchTests {
    nonisolated static let builtIn = AudioInputDevice(uid: "built-in", name: "MacBook Pro Microphone", isDefault: true, isBuiltIn: true)
    nonisolated static let usb = AudioInputDevice(uid: "usb", name: "USB Mic", isDefault: false)

    private func micTake(_ label: String, outcomes: [MicSwitchOutcome], clock: any Clock<Duration> = ContinuousClock()) async throws -> (AppModel, SwitchingCapture) {
        let model = makeRecordingModel(label, clock: clock)
        model.inputDevicesLookup = { [Self.builtIn, Self.usb] }
        model.takeInputNameLookup = { uid in uid == "usb" ? Self.usb.name : Self.builtIn.name }
        try FileManager.default.createDirectory(at: model.inflightRecordingsURL, withIntermediateDirectories: true)
        let capture = SwitchingCapture(file: try makeTakeWAV(label, in: model.inflightRecordingsURL, prefix: "parola-mic"), outcomes: outcomes)
        model.settings.useStreaming = false
        model.takeCaptureOverride = { _ in capture }
        model.startRecording(source: .microphone)
        let up = await waitUntil { model.recording?.state == .recording && model.liveSource != nil && model.recording?.device != nil }
        guard up else { throw FixtureTakeDidNotStart() }
        return (model, capture)
    }

    @Test("picking another microphone moves the take's capture for this take, names it, and leaves the setting alone")
    func pickMovesTheTake() async throws {
        let (model, capture) = try await micTake(
            "switch-pick", outcomes: [.switched(to: "USB Mic"), .switched(to: "MacBook Pro Microphone")]
        )
        #expect(model.takeCanSwitchMicrophone)

        #expect(model.chooseTakeInput("usb", name: "USB Mic"))
        await waitUntil { model.takeMicSwitch == nil && model.recording?.device == "USB Mic" }
        #expect(await capture.asked == ["usb"])
        #expect(model.inputDeviceUID.isEmpty, "the saved microphone stays System Default")
        #expect(model.recording?.state == .recording)
        #expect(model.takeMicSwitchNote == nil)

        #expect(model.chooseTakeInput("", name: "System Default"))
        await waitUntil { model.takeMicSwitch == nil && model.recording?.device == "MacBook Pro Microphone" }
        #expect(await capture.asked == ["usb", nil], "System Default asks the capture for no device")
        await model.discardTake()
    }

    @Test("a take that moved its microphone wakes on it and keeps its name")
    func wakeKeepsTheSwitchedInput() async throws {
        let (model, _) = try await micTake("switch-wake", outcomes: [.switched(to: "USB Mic")])
        model.switchTakeMicrophone(to: "usb", name: "USB Mic")
        await waitUntil { model.takeMicSwitch == nil && model.recording?.device == "USB Mic" }

        model.systemWillSleep()
        await model.systemDidWake(asleepFor: 5)
        await waitUntil { model.recording?.state == .recording }
        await settle()
        #expect(model.recording?.device == "USB Mic", "not the saved microphone's name")
        await model.discardTake()
    }

    @Test("the take's microphone menu lists System Default first, then the inputs, the one in use checked")
    func menuListsAndChecks() throws {
        let choices = AppModel.takeMicChoices(devices: [Self.builtIn, Self.usb], inUse: "USB Mic", savedUID: "")
        #expect(choices.map(\.name) == ["System Default", "MacBook Pro Microphone", "USB Mic"])
        #expect(choices.map(\.uid) == ["", "built-in", "usb"])
        #expect(choices.filter(\.checked).map(\.uid) == ["usb"])
        let atStart = AppModel.takeMicChoices(devices: [Self.builtIn, Self.usb], inUse: nil, savedUID: "")
        #expect(atStart.filter(\.checked).map(\.uid) == ["built-in"], "before the take names its input, the default it opens")

        var take = RecordingSession(takeID: 1, source: .microphone, category: .transcription, title: "Take", isStreaming: false, arming: .startingCapture)
        take.markCapturing(at: Date())
        let controls = RecordingStatusItem.controls(for: take, micMuted: false, microphones: choices, canSwitchMic: true)
        let microphone = try #require(controls.first { $0.microphones != nil })
        #expect(microphone.title == "Microphone")
        #expect(microphone.isEnabled)
        let titles = controls.map(\.title)
        #expect(titles.firstIndex(of: "Microphone") == (titles.firstIndex(of: "Mute Microphone") ?? 0) + 1, "right after Mute")
        let item = RecordingStatusItem.items(controls, target: nil).first { $0.identifier?.rawValue == "MenuBar.TakeMicrophone" }
        let rows = item?.submenu?.items ?? []
        #expect(rows.map(\.title) == ["System Default", "MacBook Pro Microphone", "USB Mic"])
        #expect(rows.map(\.state) == [.off, .off, .on])
        let withoutMic = RecordingStatusItem.controls(for: take, micMuted: nil)
        #expect(!withoutMic.contains { $0.microphones != nil }, "no microphone, no menu")
        let busy = try #require(RecordingStatusItem.controls(for: take, micMuted: false, microphones: choices).first { $0.microphones != nil })
        #expect(!busy.isEnabled, "listed but not pickable while the take can't switch")
    }

    @Test("a switch that went back to the old microphone says so in the take's warning slot, which clears after a while")
    func fallbackIsTold() async throws {
        let clock = TestClock()
        let (model, _) = try await micTake("switch-fallback", outcomes: [.keptPrevious("MacBook Pro Microphone")], clock: clock)

        let sleepers = clock.sleeperCount
        model.switchTakeMicrophone(to: "usb", name: "USB Mic")
        await waitUntil { model.takeMicSwitchNote != nil && clock.sleeperCount > sleepers }
        let take = try #require(model.recording)
        let warning = TakeRemote.warning(for: take, in: model)
        #expect(warning?.message == "Couldn't switch to USB Mic. Still recording with MacBook Pro Microphone.")
        #expect(warning?.symbol == "mic.badge.xmark")
        #expect(model.recording?.device == "MacBook Pro Microphone")
        #expect(model.recording?.state == .recording)

        clock.advance(by: AppModel.micSwitchNoteLife)
        await waitUntil { model.takeMicSwitchNote == nil }
        await model.discardTake()
    }

    @Test("a mic take whose new and old microphones both fail stops as one whose microphone stopped, and keeps its file")
    func bothFailingStopsAMicTake() async throws {
        let (model, capture) = try await micTake("switch-both", outcomes: [.stopped])
        model.settings.recordingStopAction = .saveAudioOnly

        model.switchTakeMicrophone(to: "usb", name: "USB Mic")
        await waitUntil { model.takeStopReason != nil }
        #expect(model.takeStopReason == AppModel.micStoppedTakeMessage())
        #expect(model.takeMicSwitchNote == nil, "the stop says it; the switch adds nothing")
        #expect(!(await capture.cancelled), "what it recorded is kept, not thrown away")
        await waitUntil { !model.recordingActive }
    }

    @Test("a mute stays on across a switch")
    func muteCarriesAcross() async throws {
        let (model, _) = try await micTake("switch-mute", outcomes: [.switched(to: "USB Mic")])
        #expect(model.setTakeMicMuted(true))

        model.switchTakeMicrophone(to: "usb", name: "USB Mic")
        await waitUntil { model.takeMicSwitch == nil && model.recording?.device == "USB Mic" }
        #expect(model.takeMicMuted)
        #expect(model.takeCaptureMute.isHeld)
        await model.discardTake()
    }

    @Test("a meeting whose microphone stops records on, offers the default microphone in its lane, and comes back on it")
    func meetingOffersTheDefault() async throws {
        let model = makeRecordingModel("switch-meeting")
        model.inputDevicesLookup = { [Self.builtIn, Self.usb] }
        model.takeInputNameLookup = { _ in Self.usb.name }
        try FileManager.default.createDirectory(at: model.inflightRecordingsURL, withIntermediateDirectories: true)
        let mic = SwitchingCapture(
            file: try makeTakeWAV("switch-meeting-mic", in: model.inflightRecordingsURL, prefix: "parola-mic"), outcomes: [.stopped]
        )
        model.micTrackCaptureOverride = { mic }
        let macFile = try armMeteredTake(model, source: .systemAudio)
        defer { try? FileManager.default.removeItem(at: macFile) }
        await waitUntil(timeoutMs: 10_000) { model.takeMicTrackState == .recording && model.takeMicDevice == "USB Mic" }
        #expect(model.takeHasMicrophone)
        #expect(model.takeMicSwitchOffer == nil, "nothing is offered while the microphone records")

        model.switchTakeMicrophone(to: "built-in", name: "MacBook Pro Microphone")
        await waitUntil { model.takeMicTrackState == .stopped }
        #expect(model.recording?.state == .recording, "the Mac audio records on")
        #expect(StageBand.lostMicNote(model.takeMicTrackState) == "Microphone stopped")
        await waitUntil { model.takeMicSwitchOffer == "MacBook Pro Microphone" }
        #expect(AppModel.micSwitchOfferTitle("MacBook Pro Microphone") == "Switch to MacBook Pro Microphone")

        model.switchTakeMicrophone(to: "", name: "MacBook Pro Microphone")
        await waitUntil { model.takeMicSwitch == nil && model.takeMicDevice == "MacBook Pro Microphone" }
        #expect(await mic.asked == ["built-in", nil], "the offer asks for the system default")
        let macMeter = try #require(model.recordingLevelMeter)
        let back = await waitUntil(timeoutMs: 10_000) {
            macMeter.record(0.6)
            mic.levelMeter.record(0.7)
            return model.takeMicTrackState == .recording
        }
        #expect(back, "readings bring the lane back")
        #expect(model.takeMicSwitchOffer == nil)
        await model.discardTake()
        await waitUntil { !model.recordingActive }
    }

    @Test("while a switch runs, the take's warning slot and the Stage's device menu say which microphone it is moving to")
    func switchingIsShown() async throws {
        let (model, capture) = try await micTake("switch-shown", outcomes: [.switched(to: "USB Mic")])
        await capture.holdSwitches()

        model.switchTakeMicrophone(to: "usb", name: "USB Mic")
        let take = try #require(model.recording)
        let switching = TakeRemote.warning(for: take, in: model)
        #expect(switching?.message == "Switching to USB Mic…")
        let target = model.takeMicSwitch?.target
        #expect(StageDeviceMenu.help(canChoose: model.takeCanSwitchMicrophone, switchingTo: target) == "Switching to USB Mic…")
        await waitUntil { await capture.asked == ["usb"] }
        await capture.releaseSwitch()
        await waitUntil { model.takeMicSwitch == nil && model.recording?.device == "USB Mic" }
        let after = try #require(model.recording)
        #expect(TakeRemote.warning(for: after, in: model) == nil)
        #expect(StageDeviceMenu.help(canChoose: model.takeCanSwitchMicrophone) == "Choose the microphone Parola records from")
        await model.discardTake()
    }

    @Test("System Default while the take already listens on the default input changes nothing")
    func systemDefaultOnTheDefaultDoesNothing() async throws {
        let (model, capture) = try await micTake("switch-default", outcomes: [])
        await waitUntil { model.takeInputDevices.count == 2 }
        #expect(model.recording?.device == "MacBook Pro Microphone")

        #expect(model.chooseTakeInput("", name: "System Default"))
        #expect(model.takeMicSwitch == nil)
        await settle()
        #expect(await capture.asked.isEmpty, "the engine isn't restarted for nothing")
        let devices = [Self.builtIn, Self.usb]
        #expect(AppModel.pickMovesInput("", inUse: "usb", devices: devices))
        #expect(!AppModel.pickMovesInput("usb", inUse: "usb", devices: devices))
        await model.discardTake()
    }

    @Test("reading the Mac's inputs again while a read is still out asks CoreAudio once")
    func inputReadsDoNotPileUp() async throws {
        let model = makeRecordingModel("switch-reads")
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let answer = DispatchSemaphore(value: 0)
        model.inputDevicesLookup = {
            calls.withLock { $0 += 1 }
            _ = answer.wait(timeout: .now() + 10)
            return [Self.builtIn]
        }

        model.refreshTakeInputDevices()
        await waitUntil { calls.withLock { $0 } == 1 }
        model.refreshTakeInputDevices()
        model.refreshTakeInputDevices()
        for _ in 0..<3 { answer.signal() }
        await waitUntil { model.takeInputDevices == [Self.builtIn] }
        await settle()
        let asked = calls.withLock { $0 }
        #expect(asked == 1)
        model.refreshTakeInputDevices()
        await waitUntil { calls.withLock { $0 } == 2 }
    }

    @Test("a take with no microphone has no menu and nothing to switch")
    func noMicrophoneNoMenu() async throws {
        let model = makeRecordingModel("switch-no-mic")
        model.settings.meetingRecordsMicrophone = false
        try await startMeteredTake(model, source: .systemAudio)
        #expect(!model.takeHasMicrophone)
        #expect(!model.takeCanSwitchMicrophone)
        #expect(!model.chooseTakeInput("usb", name: "USB Mic"))
        #expect(model.takeMicSwitch == nil)
        await model.discardTake()
    }

    @Test("the Stage's device menu picks during a count-in or once the take can switch, and says so")
    func stageMenuWording() throws {
        #expect(StageDeviceMenu.canChoose(countingIn: true, canSwitch: false))
        #expect(StageDeviceMenu.canChoose(countingIn: false, canSwitch: true))
        #expect(!StageDeviceMenu.canChoose(countingIn: false, canSwitch: false))
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        let it = try #require(Bundle(path: path))
        #expect(AppModel.micSwitchFailedMessage(target: "USB Mic", still: "MacBook Pro Microphone", bundle: it)
            == "Non sono riuscito a passare a USB Mic. La registrazione continua su MacBook Pro Microphone.")
        #expect(AppModel.micSwitchFailedMessage(target: "USB Mic", still: nil) == "Couldn't switch to USB Mic.")
        #expect(AppModel.micSwitchOfferTitle("AirPods", bundle: it) == "Passa a AirPods")
        #expect(AppModel.micSwitchingMessage("AirPods", bundle: it) == "Passaggio a AirPods…")
    }
}
