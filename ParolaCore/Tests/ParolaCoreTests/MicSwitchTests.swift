import AVFoundation
import Foundation
import Testing
@testable import ParolaCore

private func scratchWAV() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("parola-mic-switch-\(UUID().uuidString).wav")
}

/// Ten buffers of a tenth of a second each, the hardware's clock moving with them as a real input's would.
private func deliverSecond(from engine: FakeMicEngine, on hardware: FakeMicHardware, amplitude: Float = 0.5) {
    for _ in 0..<10 {
        hardware.advance(.milliseconds(100))
        engine.deliver(engine.tone(amplitude: amplitude))
    }
}

/// A second as `deliverSecond` delivers it, its last buffer quieter than the rest, then waits until the capture has metered
/// that one, which it does as it writes it.
private func deliverWrittenSecond(from engine: FakeMicEngine, on hardware: FakeMicHardware, to mic: MicAudioSource) async {
    for _ in 0..<9 {
        hardware.advance(.milliseconds(100))
        engine.deliver(engine.tone())
    }
    hardware.advance(.milliseconds(100))
    let last = engine.tone(amplitude: 0.25)
    engine.deliver(last)
    let level = AudioLevel.normalised(of: last)
    await pollUntil("the second to be written") { mic.levelMeter.level == level }
}

/// Frames at 16 kHz in `seconds`.
private func frames(_ seconds: Double) -> Int { Int(seconds * 16_000) }

private let usbMic = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!

/// Runs a switch to its answer: each engine the switch opens gets one buffer once the capture takes it as its own, after
/// `beforeFirstBuffer` for the first of them, and the watch's clock moves on whenever something waits on it.
private func runSwitch(
    _ mic: MicAudioSource, to uid: String?, on hardware: FakeMicHardware, clock: TestClock,
    beforeFirstBuffer: (() -> Void)? = nil, sourceLocation: SourceLocation = #_sourceLocation
) async -> MicSwitchOutcome? {
    let answer = Awaitable<MicSwitchOutcome?>(nil)
    let switching = Task {
        let outcome = await mic.switchInput(to: uid)
        answer.update { $0 = outcome }
    }
    var fed = hardware.engines.map(ObjectIdentifier.init)
    let earlier = fed.count
    await pollUntil("the switch to answer", sourceLocation: sourceLocation) {
        if answer.value != nil { return true }
        if let engine = hardware.latest, !fed.contains(ObjectIdentifier(engine)), await mic.owns(engine) {
            if fed.count == earlier { beforeFirstBuffer?() }
            fed.append(ObjectIdentifier(engine))
            engine.deliver(engine.tone())
        }
        if clock.sleeperCount > 0 { clock.advance(by: MicWatch(clock: clock).tick) }
        return answer.value != nil
    }
    await switching.value
    return answer.value
}

private func watchedMic(file: URL, on hardware: FakeMicHardware, clock: TestClock, mute: CaptureMute? = nil) -> MicAudioSource {
    MicAudioSource(
        deviceUID: nil, filePrefix: "", fileURL: file, sink: nil, captureMute: mute, hardware: hardware.hardware, watch: MicWatch(clock: clock)
    )
}

@Suite("Microphone switch mid-take")
struct MicSwitchTests {
    @Test("a restart while the old input's buffers are still queued fills the new engine's gap, not theirs", .timeLimit(.minutes(1)))
    func restartWithQueuedBuffersFillsTheGap() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.useManualTime()
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = MicAudioSource.watched(file: file, on: hardware, clock: clock)
        try await mic.start()
        let first = try #require(hardware.latest)

        deliverSecond(from: first, on: hardware)
        try await mic.restartCapture()
        let second = try #require(hardware.latest)
        #expect(second !== first)
        hardware.advance(.milliseconds(1_300))
        deliverSecond(from: second, on: hardware)
        _ = try await mic.prepare()

        let written = try samples(in: file)
        #expect(abs(written.count - frames(3.3)) <= 1_600, "the file is as long as the take: \(written.count) frames")
        let gap = written.dropFirst(frames(1.0) + 400).prefix(frames(1.3) - 800)
        #expect(gap.count == frames(1.3) - 800)
        #expect((gap.map(abs).max() ?? 1) == 0, "the stretch between the two engines is silence")
    }

    @Test("a switch to an input at another rate keeps one file as long as the take, its gap written as zeros of the measured length", .timeLimit(.minutes(1)))
    func switchKeepsTheTimeline() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.addDevice("usb", format: usbMic, name: "USB Mic")
        hardware.useManualTime()
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = watchedMic(file: file, on: hardware, clock: clock)
        let reports = CaptureReports()
        await reports.attach(to: mic)
        try await mic.start()
        let builtIn = try #require(hardware.latest)

        deliverSecond(from: builtIn, on: hardware)
        let outcome = await runSwitch(mic, to: "usb", on: hardware, clock: clock) { hardware.advance(.milliseconds(1_400)) }
        #expect(outcome == .switched(to: "USB Mic"))
        let usb = try #require(hardware.latest)
        #expect(usb.tapFormat?.sampleRate == 24_000, "the new input is tapped at its own rate")
        #expect(!builtIn.isRunning)
        #expect(hardware.openedUIDs == [nil, "usb"])
        for _ in 0..<9 {
            hardware.advance(.milliseconds(100))
            usb.deliver(usb.tone())
        }
        _ = try await mic.prepare()

        let written = try samples(in: file)
        #expect(abs(written.count - frames(3.3)) <= 1_600, "one file as long as the take: \(written.count) frames")
        let gap = written.dropFirst(frames(1.0) + 400).prefix(frames(1.3) - 800)
        #expect((gap.map(abs).max() ?? 1) == 0, "the switch's 1.3 s are silence")
        #expect((written.dropFirst(frames(2.3) + 400).map(abs).max() ?? 0) > 0.2, "the new input's audio follows it")
        #expect(reports.ends.value == 0)
        #expect(reports.notes.value.isEmpty, "a switch someone asked for says nothing of its own")
    }

    @Test("an input that won't start is tried, then the capture goes back to the one it had and the file carries on", .timeLimit(.minutes(1)))
    func refusedInputFallsBack() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.addDevice("usb", format: usbMic, name: "USB Mic", fails: true)
        hardware.useManualTime()
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = watchedMic(file: file, on: hardware, clock: clock)
        let reports = CaptureReports()
        await reports.attach(to: mic)
        try await mic.start()
        let first = try #require(hardware.latest)

        deliverSecond(from: first, on: hardware)
        let outcome = await runSwitch(mic, to: "usb", on: hardware, clock: clock) { hardware.advance(.milliseconds(2_100)) }
        #expect(outcome == .keptPrevious("MacBook Pro Microphone"))
        let watch = MicWatch(clock: clock)
        #expect(hardware.openedUIDs == [nil] + Array(repeating: "usb", count: watch.attempts) + [nil], "each try, then back")
        let back = try #require(hardware.latest)
        #expect(back.isRunning)
        for _ in 0..<9 {
            hardware.advance(.milliseconds(100))
            back.deliver(back.tone())
        }
        _ = try await mic.prepare()

        let written = try samples(in: file)
        #expect(abs(written.count - frames(4.0)) <= 1_600, "the file carries on in time: \(written.count) frames")
        #expect((written.dropFirst(frames(1.0) + 400).prefix(frames(2.0) - 800).map(abs).max() ?? 1) == 0)
        #expect(reports.ends.value == 0)
    }

    @Test("an input gone between the menu and the pick is refused, never swapped for the default", .timeLimit(.minutes(1)))
    func vanishedInputIsRefused() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        let mic = watchedMic(file: scratchWAV(), on: hardware, clock: clock)
        try await mic.start()
        let first = try #require(hardware.latest)
        first.deliver(first.tone())

        let outcome = await runSwitch(mic, to: "unplugged", on: hardware, clock: clock)
        #expect(outcome == .keptPrevious("MacBook Pro Microphone"))
        #expect(hardware.openedUIDs == [nil, "unplugged", nil])
        #expect(hardware.engines.count == 2, "no engine was opened for an input that isn't there")
        await mic.cancel()
    }

    @Test("when neither input comes up the capture ends as a lost microphone does, and its file keeps what was written", .timeLimit(.minutes(1)))
    func bothFailingEndsTheCapture() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.addDevice("usb", format: usbMic, name: "USB Mic", fails: true)
        hardware.useManualTime()
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = watchedMic(file: file, on: hardware, clock: clock)
        let reports = CaptureReports()
        await reports.attach(to: mic)
        try await mic.start()
        let first = try #require(hardware.latest)
        deliverSecond(from: first, on: hardware)
        await pollUntil("the second to be written") { mic.levelMeter.lastSound != nil }
        let attempts = MicWatch(clock: clock).attempts
        hardware.failNextStarts(attempts)

        let outcome = await runSwitch(mic, to: "usb", on: hardware, clock: clock)
        #expect(outcome == .stopped)
        #expect(hardware.openedUIDs == [nil] + Array(repeating: "usb", count: attempts) + [nil], "the previous input gets one try")
        #expect(reports.ends.value == 1, "the end is told once, as for a microphone that stopped for good")
        await pollUntil("every engine to be stopped") { hardware.engines.allSatisfy { !$0.isRunning } }
        let url = try await mic.prepare()
        #expect(url == file)
        let written = try samples(in: file)
        // The converter still holds the last of the second, as it does at the end of any take.
        #expect(written.count <= frames(1.0) && written.count >= frames(1.0) - 2_048, "what was recorded is all there: \(written.count) frames")
    }

    @Test("a held mute stays on across a switch, and audio after it comes through", .timeLimit(.minutes(1)))
    func muteHoldsAcrossASwitch() async throws {
        let clock = TestClock()
        let mute = CaptureMute()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.addDevice("usb", format: usbMic, name: "USB Mic")
        hardware.useManualTime()
        hardware.advance(.seconds(-60))
        let record = SinkRecord()
        let mic = MicAudioSource(
            deviceUID: nil, filePrefix: "", fileURL: nil, sink: record.sink, captureMute: mute, hardware: hardware.hardware,
            watch: MicWatch(clock: clock)
        )
        try await mic.start()
        let first = try #require(hardware.latest)

        // Time moves with each buffer: one that comes at once was heard before the hold, and isn't muted by it.
        func deliver(from engine: FakeMicEngine) {
            hardware.advance(.milliseconds(100))
            engine.deliver(engine.tone())
        }
        func now() -> ContinuousClock.Instant { MicAudioSource.instant(ofHostTime: hardware.hostTime(before: .zero)) }
        mute.hold(from: now() - .milliseconds(10))
        for _ in 0..<5 { deliver(from: first) }
        #expect(await runSwitch(mic, to: "usb", on: hardware, clock: clock) == .switched(to: "USB Mic"))
        let usb = try #require(hardware.latest)
        for _ in 0..<5 { deliver(from: usb) }
        await record.samples.wait(until: { $0.count >= 16_000 }, "both inputs' muted audio")
        #expect(record.peak == 0, "both inputs' audio while muted is silence")
        let muted = record.samples.value.count

        mute.release(at: now() + .milliseconds(10))
        for _ in 0..<5 { deliver(from: usb) }
        await record.samples.wait(until: { $0.count >= muted + 7_000 }, "the audio after the unmute")
        #expect((record.samples.value.dropFirst(muted + 400).map(abs).max() ?? 0) > 0.2, "what came after the unmute is heard")
        await mic.cancel()
    }

    @Test("a switch brings an ended capture back in the same file, its gap filled however long, a pause left out, and a second end is told again", .timeLimit(.minutes(1)))
    func switchRevivesAnEndedCapture() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.useManualTime()
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = watchedMic(file: file, on: hardware, clock: clock)
        let reports = CaptureReports()
        await reports.attach(to: mic)
        try await mic.start()
        let first = try #require(hardware.latest)
        deliverSecond(from: first, on: hardware)
        await look(clock)

        hardware.setFormats([AVAudioFormat()])
        hardware.setHasInput(false)
        first.move(to: MicInputSignature(deviceID: 77, sampleRate: 48_000, channels: 1))
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first.changeObject)
        await drive(clock, "the end") { reports.ends.value == 1 }

        hardware.advance(.seconds(3))
        await mic.setPaused(true)
        hardware.advance(.seconds(100))
        await mic.setPaused(false)
        hardware.advance(.seconds(40))
        hardware.addDevice("usb", format: usbMic, name: "USB Mic")
        hardware.setHasInput(true)
        let outcome = await runSwitch(mic, to: "usb", on: hardware, clock: clock) { hardware.advance(.milliseconds(100)) }
        #expect(outcome == .switched(to: "USB Mic"))
        let usb = try #require(hardware.latest)
        for _ in 0..<9 {
            hardware.advance(.milliseconds(100))
            usb.deliver(usb.tone())
        }
        await pollUntil("the new input's audio to land") { mic.levelMeter.lastSound != nil }

        hardware.removeDevice("usb")
        hardware.setHasInput(false)
        usb.move(to: MicInputSignature(deviceID: 78, sampleRate: 24_000, channels: 1))
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: usb.changeObject)
        await drive(clock, "the second end") { reports.ends.value == 2 }
        _ = try await mic.prepare()

        let written = try samples(in: file)
        #expect(abs(written.count - frames(45)) <= 1_600, "1 s, the 43 s of take time it missed, then 1 s: \(written.count) frames")
        // A resume resets the converter, so the old input's last few milliseconds are cut there, as at any pause.
        #expect((written.dropFirst(frames(1.0) + 400).prefix(frames(43) - 2_000).map(abs).max() ?? 1) == 0)
        #expect((written.suffix(frames(0.8)).map(abs).max() ?? 0) > 0.2)
    }

    @Test("a pause during a switch that falls back keeps the take's time: the file is as long as the take and the audio after it lands where the clock says", .timeLimit(.minutes(1)))
    func pauseDuringASwitchKeepsItsGap() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.addDevice("usb", format: usbMic, name: "USB Mic", fails: true)
        hardware.useManualTime()
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = watchedMic(file: file, on: hardware, clock: clock)
        try await mic.start()
        let first = try #require(hardware.latest)
        await deliverWrittenSecond(from: first, on: hardware, to: mic)

        let answer = Awaitable<MicSwitchOutcome?>(nil)
        let switching = Task {
            let outcome = await mic.switchInput(to: "usb")
            answer.update { $0 = outcome }
        }
        await pollUntil("the first try at the new input") { hardware.openedUIDs.count == 2 }
        hardware.advance(.seconds(2))
        await mic.setPaused(true)
        hardware.advance(.seconds(100))
        await mic.setPaused(false)
        hardware.advance(.seconds(1))
        var fallback: FakeMicEngine?
        await pollUntil("the switch to answer") {
            if answer.value != nil { return true }
            if fallback == nil, let engine = hardware.latest, engine !== first, await mic.owns(engine) {
                fallback = engine
                hardware.advance(.milliseconds(100))
                engine.deliver(engine.tone())
            }
            if clock.sleeperCount > 0 { clock.advance(by: MicWatch(clock: clock).tick) }
            return answer.value != nil
        }
        await switching.value
        #expect(answer.value == .keptPrevious("MacBook Pro Microphone"))
        let back = try #require(fallback)
        for _ in 0..<9 {
            hardware.advance(.milliseconds(100))
            back.deliver(back.tone())
        }
        _ = try await mic.prepare()

        let written = try samples(in: file)
        // Less what the converters hold back: the first input's at the resume, which resets it, and the last one's at Stop.
        #expect(abs(written.count - frames(5.0)) <= 4_000, "1 s, the 2 s before the pause and the 1 s after it, then 1 s: \(written.count) frames")
        #expect((written.dropFirst(frames(1.0) + 400).prefix(frames(3.0) - 2_400).map(abs).max() ?? 1) == 0, "the switch's take time is silence")
        #expect((written.dropFirst(frames(4.0) + 400).map(abs).max() ?? 0) > 0.2, "the audio after it comes at the take's fourth second")
    }

    @Test("pauses that fall between two buffers leave the file as long as the take, however many there are", .timeLimit(.minutes(1)),
          arguments: [(90, 10), (10, 90)])
    func pausesKeepTheTimeline(paused: Int, resumed: Int) async throws {
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.useManualTime()
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = watchedMic(file: file, on: hardware, clock: TestClock())
        try await mic.start()
        let input = try #require(hardware.latest)
        await deliverWrittenSecond(from: input, on: hardware, to: mic)
        for _ in 0..<5 {
            // `paused` ms past one buffer's end to `resumed` ms past another's, ten seconds on.
            hardware.advance(.milliseconds(paused))
            await mic.setPaused(true)
            hardware.advance(.milliseconds(10_000 - paused + resumed))
            await mic.setPaused(false)
            hardware.advance(.milliseconds(-resumed))
            await deliverWrittenSecond(from: input, on: hardware, to: mic)
        }
        _ = try await mic.prepare()

        let take = 6.0 + 5 * Double(paused - resumed) / 1_000
        let written = Int(try AVAudioFile(forReading: file).length)
        #expect(abs(written - frames(take)) <= 160, "\(take) s of take: \(written) frames")
    }

    @Test("an input that drops out for a moment and carries on leaves the moment as silence, less the Mac's sleep",
          .timeLimit(.minutes(1)), arguments: [0, 600])
    func shortDropOutIsFilled(slept: Int) async throws {
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.useManualTime()
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = watchedMic(file: file, on: hardware, clock: TestClock())
        try await mic.start()
        let input = try #require(hardware.latest)

        deliverSecond(from: input, on: hardware)
        hardware.sleep(.seconds(slept))
        hardware.advance(.milliseconds(1_200))
        deliverSecond(from: input, on: hardware)
        _ = try await mic.prepare()

        #expect(hardware.engines.count == 1)
        let length = Int(try AVAudioFile(forReading: file).length), written = try samples(in: file)
        #expect(abs(length - frames(3.2)) <= 16, "1 s, the 1.2 s it was out, 1 s: \(length) frames")
        let gap = written.dropFirst(frames(1.0) + 160).prefix(frames(1.2) - 320)
        #expect((gap.map(abs).max() ?? 1) == 0, "the drop-out is silence")
        #expect((written.dropFirst(frames(2.2) + 160).prefix(1_600).map(abs).max() ?? 0) > 0.2, "what was said next is at its own time")
    }

    @Test("buffers stamped a few milliseconds off, or handed over seconds late in one go, add nothing", .timeLimit(.minutes(1)))
    func jitterAndLateBuffersAddNothing() async throws {
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.useManualTime()
        let record = SinkRecord()
        let mic = MicAudioSource.sampling(into: record.sink, on: hardware)
        try await mic.start()
        let input = try #require(hardware.latest)

        let jitter = AVAudioTime.hostTime(forSeconds: 0.008)
        var late: [UInt64] = []
        for index in 0..<1_500 {
            hardware.advance(.milliseconds(100))
            let stamp = hardware.hostTime(before: .milliseconds(100)) + (index.isMultiple(of: 2) ? jitter : 0)
            late.append(stamp)
            guard index % 100 < 70 || index % 100 == 99 else { continue }
            for stamp in late { input.deliver(input.tone(), hostTime: stamp) }
            late = []
        }
        await record.samples.wait(until: { $0.count >= frames(150) - 1_600 }, "the samples")
        await mic.cancel()

        #expect(abs(record.samples.value.count - frames(150)) <= 1, "two and a half minutes: \(record.samples.value.count) frames")
    }

    @Test("an input that is out for over a minute and comes back by itself leaves the file as long as the take, less the Mac's sleep",
          .timeLimit(.minutes(1)), arguments: [0, 600])
    func longOutageIsFilled(slept: Int) async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.useManualTime()
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = watchedMic(file: file, on: hardware, clock: clock)
        try await mic.start()
        let first = try #require(hardware.latest)
        await deliverWrittenSecond(from: first, on: hardware, to: mic)
        await look(clock)

        hardware.sleep(.seconds(slept))
        hardware.advance(.seconds(68))
        first.move(to: MicInputSignature(deviceID: 77, sampleRate: 48_000, channels: 1))
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first.changeObject)
        await drive(clock, "the restart to open its engine") { hardware.engines.count == 2 }
        let back = try #require(hardware.latest)
        await pollUntil("the capture to own the new input") { await mic.owns(back) }
        deliverSecond(from: back, on: hardware)
        _ = try await mic.prepare()

        let written = Int(try AVAudioFile(forReading: file).length)
        #expect(abs(written - frames(70)) <= 800, "1 s, the 68 s it was out, 1 s: \(written) frames")
    }

    @Test("a capture that ended during a pause and is brought back later fills from the resume", .timeLimit(.minutes(1)))
    func endedDuringAPauseFillsFromTheResume() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.addDevice("usb", format: usbMic, name: "USB Mic", fails: true)
        hardware.useManualTime()
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = watchedMic(file: file, on: hardware, clock: clock)
        let reports = CaptureReports()
        await reports.attach(to: mic)
        try await mic.start()
        let first = try #require(hardware.latest)
        await deliverWrittenSecond(from: first, on: hardware, to: mic)

        hardware.advance(.milliseconds(500))
        await mic.setPaused(true)
        hardware.failNextStarts(MicWatch(clock: clock).attempts)
        #expect(await runSwitch(mic, to: "usb", on: hardware, clock: clock) == .stopped)
        #expect(reports.ends.value == 1)
        hardware.advance(.seconds(100))
        await mic.setPaused(false)
        hardware.advance(.seconds(20))
        hardware.addDevice("headset", format: usbMic, name: "Headset")
        let outcome = await runSwitch(mic, to: "headset", on: hardware, clock: clock) { hardware.advance(.milliseconds(100)) }
        #expect(outcome == .switched(to: "Headset"))
        let headset = try #require(hardware.latest)
        for _ in 0..<9 {
            hardware.advance(.milliseconds(100))
            headset.deliver(headset.tone())
        }
        _ = try await mic.prepare()

        let written = try samples(in: file)
        #expect(abs(written.count - frames(22.5)) <= 4_000, "1 s, the half before the pause, the 20 s from the resume to the switch, then 1 s: \(written.count) frames")
        #expect((written.dropFirst(frames(1.0) + 400).prefix(frames(20.5) - 2_400).map(abs).max() ?? 1) == 0)
        #expect((written.dropFirst(frames(21.5) + 400).map(abs).max() ?? 0) > 0.2, "the new input's audio comes where the take's clock is")
    }

    @Test("a switch asked for while the capture restarts by itself waits for that restart, then moves", .timeLimit(.minutes(1)))
    func switchWaitsForARestartInFlight() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.addDevice("usb", format: usbMic, name: "USB Mic")
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = watchedMic(file: file, on: hardware, clock: clock)
        try await mic.start()
        let first = try #require(hardware.latest)
        first.deliver(first.tone())
        await look(clock)

        let wedged = DispatchSemaphore(value: 0)
        hardware.hangNextStarts(1, on: wedged)
        first.move(to: MicInputSignature(deviceID: 77, sampleRate: 48_000, channels: 1))
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first.changeObject)
        await drive(clock, "the restart to open its engine") { hardware.engines.count == 2 }

        let answer = Awaitable<MicSwitchOutcome?>(nil)
        let switching = Task {
            let outcome = await mic.switchInput(to: "usb")
            answer.update { $0 = outcome }
        }
        await pollUntil("the switch to wait for the restart") { await mic.waitsForRestart() }
        #expect(hardware.openedUIDs == [nil, nil], "nothing opens for the switch while the restart runs")
        wedged.signal()
        await drive(clock, feed: {
            if let usb = hardware.latest, usb.tapFormat?.sampleRate == 24_000 { usb.deliver(usb.tone()) }
        }, "the switch to answer") { answer.value != nil }
        await switching.value

        #expect(answer.value == .switched(to: "USB Mic"))
        #expect(hardware.openedUIDs == [nil, nil, "usb"])
        #expect(!hardware.engines[1].isRunning, "the restart's engine gave way to the switch")
        #expect(hardware.latest?.isRunning == true)
        _ = try await mic.prepare()
    }

    @Test("the tail a restart flushes from a buffer with no capture time is muted by when that buffer arrived", .timeLimit(.minutes(1)))
    func flushedUntimedTailIsMutedByItsArrival() async throws {
        let clock = TestClock()
        let mute = CaptureMute()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = watchedMic(file: file, on: hardware, clock: clock, mute: mute)
        try await mic.start()
        let first = try #require(hardware.latest)

        let started = ContinuousClock.now
        hardware.skipAhead(.seconds(-5))
        mute.hold(from: started - .seconds(10))
        for _ in 0..<5 { first.deliver(first.tone(), untimed: true) }
        try await mic.restartCapture()
        let second = try #require(hardware.latest)
        mute.release(at: started - .seconds(1))
        for _ in 0..<5 { second.deliver(second.tone(), untimed: true) }
        _ = try await mic.prepare()

        let written = try samples(in: file)
        #expect(written.count >= 12_000)
        #expect((written.map(abs).max() ?? 1) == 0, "the first input's last samples are muted with the rest of what it heard")
    }

    @Test("a stop during a switch leaves no microphone running and nothing to say", .timeLimit(.minutes(1)))
    func stopDuringASwitch() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.addDevice("usb", format: usbMic, name: "USB Mic")
        let mic = watchedMic(file: scratchWAV(), on: hardware, clock: clock)
        let reports = CaptureReports()
        await reports.attach(to: mic)
        try await mic.start()
        let first = try #require(hardware.latest)
        first.deliver(first.tone())

        let answer = Awaitable<MicSwitchOutcome?>(nil)
        let switching = Task {
            let outcome = await mic.switchInput(to: "usb")
            answer.update { $0 = outcome }
        }
        await pollUntil("the new input to be taken") {
            guard let usb = hardware.latest, usb !== first else { return false }
            return await mic.owns(usb)
        }
        await mic.cancel()
        await drive(clock, "the switch to give up") { answer.value != nil }
        await switching.value
        #expect(answer.value == .unavailable)
        await pollUntil("every engine to be stopped") { hardware.engines.allSatisfy { !$0.isRunning } }
        #expect(reports.ends.value == 0)
    }
}
