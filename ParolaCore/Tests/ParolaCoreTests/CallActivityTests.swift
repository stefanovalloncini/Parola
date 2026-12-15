#if os(macOS)
import CoreAudio
import Foundation
import Testing
import os
@testable import ParolaCore

@Suite("Call activity")
struct CallActivityTests {
    private static let watched: Set<String> = ["com.google.Chrome", "com.apple.Safari", "us.zoom.xos"]
    private static let ownPID: Int32 = 100

    private func owner(_ process: AudioProcessInfo, responsibleApps: [Int32: String] = [:]) -> CallActivity.Owner? {
        CallActivity.owner(of: process, watched: Self.watched, ownPID: Self.ownPID, bundleIDOfPID: { responsibleApps[$0] })
    }

    @Test("a helper whose bundle ID sits under a watched app belongs to that app")
    func helperBelongsToItsApp() {
        let helper = AudioProcessInfo(pid: 200, bundleID: "com.google.Chrome.helper.Renderer", runsInput: true, runsOutput: false)
        #expect(owner(helper) == CallActivity.Owner(bundleID: "com.google.Chrome", isWatched: true))
        let lookalike = AudioProcessInfo(pid: 201, bundleID: "com.google.ChromeRemote", runsInput: true, runsOutput: false)
        #expect(owner(lookalike) == CallActivity.Owner(bundleID: "com.google.ChromeRemote", isWatched: false), "a prefix without the dot is another app")
    }

    @Test("a process with an unrelated bundle ID belongs to the watched app macOS holds responsible for it")
    func responsibleAppDecides() {
        let webKit = AudioProcessInfo(pid: 300, bundleID: "com.apple.WebKit.GPU", runsInput: true, runsOutput: true, responsiblePID: 250)
        let found = owner(webKit, responsibleApps: [250: "com.apple.Safari"])
        #expect(found == CallActivity.Owner(bundleID: "com.apple.Safari", isWatched: true))

        let stranger = AudioProcessInfo(pid: 301, bundleID: "org.example.Daemon", runsInput: true, runsOutput: true, responsiblePID: 251)
        #expect(owner(stranger, responsibleApps: [251: "org.example.App"]) == CallActivity.Owner(bundleID: "org.example.App", isWatched: false))
        #expect(owner(stranger) == CallActivity.Owner(bundleID: "org.example.Daemon", isWatched: false), "without a responsible app it keeps its own ID")
    }

    @Test("Parola's own process never counts, whatever it runs")
    func ownProcessNeverCounts() {
        let own = AudioProcessInfo(pid: Self.ownPID, bundleID: "us.zoom.xos", runsInput: true, runsOutput: true)
        #expect(owner(own) == nil)
        let helper = AudioProcessInfo(pid: 400, bundleID: "com.google.Chrome.helper", runsInput: true, runsOutput: true, responsiblePID: Self.ownPID)
        #expect(owner(helper) == nil)
        let reading = CallActivity.reading(
            of: [own, helper], watched: Self.watched, ownPID: Self.ownPID, bundleIDOfPID: { _ in nil }
        )
        #expect(reading == CallActivity.Reading())
    }

    @Test("an unwatched app that holds the microphone is listed but never starts a call")
    func unwatchedAppIsListedOnly() {
        let voiceMemos = AudioProcessInfo(pid: 500, bundleID: "com.apple.VoiceMemos", runsInput: true, runsOutput: true)
        let zoom = AudioProcessInfo(pid: 501, bundleID: "us.zoom.xos", runsInput: true, runsOutput: false)
        let reading = CallActivity.reading(
            of: [voiceMemos, zoom], watched: Self.watched, ownPID: Self.ownPID, bundleIDOfPID: { _ in nil }
        )
        #expect(reading.micUsers == [
            CallActivity.Owner(bundleID: "com.apple.VoiceMemos", isWatched: false),
            CallActivity.Owner(bundleID: "us.zoom.xos", isWatched: true),
        ])
        #expect(reading.micHolders == ["us.zoom.xos"])
        #expect(reading.players.isEmpty)

        var tracker = CallTracker()
        let start = ContinuousClock.now
        #expect(tracker.update(micHolders: reading.micHolders, players: reading.players, at: start).isEmpty)
        #expect(tracker.update(micHolders: reading.micHolders, players: reading.players, at: start.advanced(by: .seconds(60))).isEmpty)
        #expect(tracker.inCall.isEmpty)
    }

    @Test("input and output counted across an app's processes, not in one, start the call")
    func inputAndOutputAcrossProcesses() {
        let microphone = AudioProcessInfo(pid: 600, bundleID: "us.zoom.xos", runsInput: true, runsOutput: false)
        let speaker = AudioProcessInfo(pid: 601, bundleID: "us.zoom.xos.helper", runsInput: false, runsOutput: true)
        let reading = CallActivity.reading(
            of: [microphone, speaker], watched: Self.watched, ownPID: Self.ownPID, bundleIDOfPID: { _ in nil }
        )
        #expect(reading.micHolders == ["us.zoom.xos"])
        #expect(reading.players == ["us.zoom.xos"])
    }

    @Test("FaceTime's call daemon starts and ends a FaceTime call, and no other system service does")
    func faceTimeDaemonIsTheFaceTimeCall() {
        let watched: Set<String> = ["com.apple.FaceTime", "us.zoom.xos"]
        let faceTime = "com.apple.FaceTime"
        func read(_ processes: [AudioProcessInfo]) -> CallActivity.Reading {
            CallActivity.reading(of: processes, watched: watched, ownPID: Self.ownPID, bundleIDOfPID: { _ in nil })
        }
        let daemon = AudioProcessInfo(pid: 955, bundleID: "com.apple.avconferenced", runsInput: true, runsOutput: true, responsiblePID: 955)
        let onCall = read([daemon])
        #expect(onCall.micHolders == [faceTime])
        #expect(onCall.players == [faceTime])
        #expect(onCall.micUsers == [CallActivity.Owner(bundleID: faceTime, isWatched: true)])

        var tracker = CallTracker()
        let start = ContinuousClock.now
        #expect(tracker.update(micHolders: onCall.micHolders, players: onCall.players, at: start).isEmpty)
        #expect(tracker.update(micHolders: onCall.micHolders, players: onCall.players, at: start.advanced(by: .seconds(3))) == [.started(faceTime)])
        let over = read([])
        #expect(tracker.update(micHolders: over.micHolders, players: over.players, at: start.advanced(by: .seconds(20))).isEmpty)
        #expect(tracker.update(micHolders: over.micHolders, players: over.players, at: start.advanced(by: .seconds(80))) == [.ended(faceTime, quiet: true)])

        let nowPlaying = AudioProcessInfo(pid: 956, bundleID: "com.apple.MediaRemoteUIService", runsInput: true, runsOutput: true, responsiblePID: 956)
        let other = read([nowPlaying])
        #expect(other.micHolders.isEmpty)
        #expect(other.micUsers == [CallActivity.Owner(bundleID: "com.apple.MediaRemoteUIService", isWatched: false)])

        #expect(CallActivity.watchedID(covering: "com.apple.avconferenced", in: ["us.zoom.xos"]) == nil)
        #expect(CallActivity.captureIDs(for: [faceTime]) == [faceTime, "com.apple.avconferenced"])
        #expect(CallActivity.captureIDs(for: ["us.zoom.xos"]) == ["us.zoom.xos"])
    }

    private let zoom = "us.zoom.xos"

    @Test("input and output for 3 s start the call once")
    func startsAfterTheSettle() {
        var tracker = CallTracker()
        let start = ContinuousClock.now
        #expect(tracker.update(micHolders: [zoom], players: [zoom], at: start).isEmpty)
        #expect(tracker.nextDeadline == start.advanced(by: .seconds(3)))
        #expect(tracker.update(micHolders: [zoom], players: [zoom], at: start.advanced(by: .seconds(2))).isEmpty)
        #expect(tracker.update(micHolders: [zoom], players: [zoom], at: start.advanced(by: .seconds(3))) == [.started(zoom)])
        #expect(tracker.update(micHolders: [zoom], players: [zoom], at: start.advanced(by: .seconds(30))).isEmpty)
        #expect(tracker.inCall == [zoom])
        #expect(tracker.nextDeadline == nil)
    }

    @Test("input alone starts nothing, and neither does a 2 s blip")
    func inputAloneOrABlipStartsNothing() {
        var tracker = CallTracker()
        let start = ContinuousClock.now
        #expect(tracker.update(micHolders: [zoom], players: [], at: start).isEmpty)
        #expect(tracker.update(micHolders: [zoom], players: [], at: start.advanced(by: .seconds(60))).isEmpty)
        #expect(tracker.nextDeadline == nil)

        #expect(tracker.update(micHolders: [zoom], players: [zoom], at: start.advanced(by: .seconds(70))).isEmpty)
        #expect(tracker.update(micHolders: [], players: [zoom], at: start.advanced(by: .seconds(72))).isEmpty)
        #expect(tracker.update(micHolders: [zoom], players: [zoom], at: start.advanced(by: .seconds(80))).isEmpty, "the blip's two seconds don't count towards the next three")
        #expect(tracker.update(micHolders: [zoom], players: [zoom], at: start.advanced(by: .seconds(82))).isEmpty)
        #expect(tracker.update(micHolders: [zoom], players: [zoom], at: start.advanced(by: .seconds(83))) == [.started(zoom)])
    }

    private func startedCall(at start: ContinuousClock.Instant) -> CallTracker {
        var tracker = CallTracker()
        _ = tracker.update(micHolders: [zoom], players: [zoom], at: start)
        _ = tracker.update(micHolders: [zoom], players: [zoom], at: start.advanced(by: .seconds(3)))
        return tracker
    }

    @Test("a 9 s gap keeps the call, and the next gap counts its own 10 s")
    func aShortGapIsTheSameCall() {
        let start = ContinuousClock.now
        var tracker = startedCall(at: start)
        let gap = start.advanced(by: .seconds(20))
        #expect(tracker.update(micHolders: [], players: [zoom], at: gap).isEmpty)
        #expect(tracker.nextDeadline == gap.advanced(by: .seconds(10)))
        #expect(tracker.update(micHolders: [], players: [zoom], at: gap.advanced(by: .seconds(9))).isEmpty)
        #expect(tracker.update(micHolders: [zoom], players: [zoom], at: gap.advanced(by: .seconds(9))).isEmpty)
        #expect(tracker.inCall == [zoom])
        #expect(tracker.nextDeadline == nil)

        let second = gap.advanced(by: .seconds(30))
        #expect(tracker.update(micHolders: [], players: [zoom], at: second).isEmpty)
        #expect(tracker.update(micHolders: [], players: [zoom], at: second.advanced(by: .seconds(9))).isEmpty)
    }

    @Test("10 s without input ends the call, quiet only when nothing plays")
    func endsAfterTheGrace() {
        let start = ContinuousClock.now
        var loud = startedCall(at: start)
        let gap = start.advanced(by: .seconds(20))
        _ = loud.update(micHolders: [], players: [zoom], at: gap)
        #expect(loud.update(micHolders: [], players: [zoom], at: gap.advanced(by: .seconds(10))) == [.ended(zoom, quiet: false)])
        #expect(loud.inCall.isEmpty)
        #expect(loud.update(micHolders: [], players: [zoom], at: gap.advanced(by: .seconds(11))).isEmpty)

        var quiet = startedCall(at: start)
        _ = quiet.update(micHolders: [], players: [], at: gap)
        #expect(quiet.update(micHolders: [], players: [], at: gap.advanced(by: .seconds(10))).isEmpty, "a muted app that let go of the microphone is not over yet")
        #expect(quiet.nextDeadline == gap.advanced(by: .seconds(60)))
        #expect(quiet.update(micHolders: [], players: [], at: gap.advanced(by: .seconds(60))) == [.ended(zoom, quiet: true)])
    }

    @Test("sound inside the minute restarts the silence")
    func soundRestartsTheSilence() {
        let start = ContinuousClock.now
        var tracker = startedCall(at: start)
        let gap = start.advanced(by: .seconds(20))
        _ = tracker.update(micHolders: [], players: [], at: gap)
        _ = tracker.update(micHolders: [], players: [zoom], at: gap.advanced(by: .seconds(5)))
        #expect(tracker.update(micHolders: [], players: [], at: gap.advanced(by: .seconds(6))).isEmpty)
        #expect(tracker.update(micHolders: [], players: [], at: gap.advanced(by: .seconds(65))).isEmpty)
        #expect(tracker.update(micHolders: [], players: [], at: gap.advanced(by: .seconds(66))) == [.ended(zoom, quiet: true)])
    }

    @Test("a quit ends the call at once, as quiet, and a quit with no call says nothing")
    func quitEndsAtOnce() {
        var tracker = startedCall(at: ContinuousClock.now)
        #expect(tracker.quit(zoom) == [.ended(zoom, quiet: true)])
        #expect(tracker.inCall.isEmpty)
        #expect(tracker.quit(zoom).isEmpty)
        #expect(tracker.quit("com.google.Chrome").isEmpty)
    }

    private final class FakeHardware: Sendable {
        private struct Calls {
            var processes: [AudioObjectID] = []
            var devices: [AudioObjectID] = []
            var adds: [(listener: AudioActivityObserver.Listener, token: UInt)] = []
            var removes: [(listener: AudioActivityObserver.Listener, token: UInt)] = []
        }

        private let calls = OSAllocatedUnfairLock(initialState: Calls())

        init(processes: [AudioObjectID], devices: [AudioObjectID]) {
            calls.withLock { $0.processes = processes; $0.devices = devices }
        }

        func setProcesses(_ objects: [AudioObjectID]) { calls.withLock { $0.processes = objects } }
        var adds: [(listener: AudioActivityObserver.Listener, token: UInt)] { calls.withLock { $0.adds } }
        var removes: [(listener: AudioActivityObserver.Listener, token: UInt)] { calls.withLock { $0.removes } }

        func token(of object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt? {
            adds.first { $0.listener.object == object && $0.listener.selector == selector }?.token
        }

        var hardware: AudioActivityObserver.Hardware {
            .init(
                processObjects: { [self] in calls.withLock { $0.processes } },
                deviceObjects: { [self] in calls.withLock { $0.devices } },
                add: { [self] listener, token in calls.withLock { $0.adds.append((listener, token)) }; return noErr },
                remove: { [self] listener, token in calls.withLock { $0.removes.append((listener, token)) }; return noErr }
            )
        }
    }

    private func observe(
        _ fake: FakeHardware, on queue: DispatchQueue, interval: DispatchTimeInterval = .milliseconds(1), _ notified: Awaitable<Int>
    ) -> @Sendable () -> Void {
        AudioActivityObserver.observe(on: queue, hardware: fake.hardware, interval: interval) { notified.increment() }
    }

    @Test("one listener per object and selector, however often the lists are read")
    func oneListenerPerObjectAndSelector() async {
        let fake = FakeHardware(processes: [5, 6], devices: [9])
        let queue = DispatchQueue(label: "activity-test-add")
        let notified = Awaitable(0)
        let stop = observe(fake, on: queue, notified)
        await notified.wait(atLeast: 1, "the first notification")

        let listeners = fake.adds.map(\.listener)
        #expect(listeners.count == 7, "two on the system object, two per process, one per device")
        #expect(Set(listeners).count == listeners.count)
        #expect(Set(listeners) == [
            .init(object: AudioObjectID(kAudioObjectSystemObject), selector: kAudioHardwarePropertyProcessObjectList),
            .init(object: AudioObjectID(kAudioObjectSystemObject), selector: kAudioHardwarePropertyDevices),
            .init(object: 5, selector: kAudioProcessPropertyIsRunningInput), .init(object: 5, selector: kAudioProcessPropertyIsRunningOutput),
            .init(object: 6, selector: kAudioProcessPropertyIsRunningInput), .init(object: 6, selector: kAudioProcessPropertyIsRunningOutput),
            .init(object: 9, selector: kAudioDevicePropertyDeviceIsRunningSomewhere),
        ])

        let listToken = fake.token(of: AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
        #expect(listToken != nil)
        AudioActivityObserver.deliver(token: listToken ?? 0)
        await notified.wait(atLeast: 2, "the notification after a change")
        queue.sync {}
        #expect(fake.adds.count == 7, "nothing is added twice")
        stop()
    }

    @Test("a vanished object's listeners are removed, and a new object gets its own")
    func vanishedObjectsAreReleased() async {
        let fake = FakeHardware(processes: [5, 6], devices: [])
        let queue = DispatchQueue(label: "activity-test-vanish")
        let notified = Awaitable(0)
        let stop = observe(fake, on: queue, notified)
        await notified.wait(atLeast: 1, "the first notification")
        let tokens = [
            fake.token(of: 6, kAudioProcessPropertyIsRunningInput), fake.token(of: 6, kAudioProcessPropertyIsRunningOutput),
        ].compactMap { $0 }
        #expect(tokens.count == 2)

        fake.setProcesses([5, 7])
        AudioActivityObserver.deliver(token: fake.token(of: 5, kAudioProcessPropertyIsRunningInput) ?? 0)
        await notified.wait(atLeast: 2, "the notification after the list changed")
        queue.sync {}

        #expect(Set(fake.removes.map(\.token)) == Set(tokens), "only the vanished object's two listeners, under the tokens they were added with")
        #expect(Set(fake.removes.map(\.listener.object)) == [6])
        #expect(fake.token(of: 7, kAudioProcessPropertyIsRunningInput) != nil)
        #expect(fake.token(of: 7, kAudioProcessPropertyIsRunningOutput) != nil)
        stop()
    }

    @Test("stop removes every listener with the token it was added under, once")
    func stopRemovesEverything() async {
        let fake = FakeHardware(processes: [5], devices: [9])
        let queue = DispatchQueue(label: "activity-test-stop")
        let notified = Awaitable(0)
        let stop = observe(fake, on: queue, notified)
        await notified.wait(atLeast: 1, "the first notification")

        stop()
        stop()
        queue.sync {}

        #expect(fake.adds.count == 5)
        #expect(Set(fake.removes.map(\.token)) == Set(fake.adds.map(\.token)))
        #expect(fake.removes.count == fake.adds.count)
        for add in fake.adds {
            #expect(fake.removes.contains { $0.listener == add.listener && $0.token == add.token })
        }
    }

    @Test("nothing is delivered after stop, not even a delivery already waiting on the queue")
    func nothingAfterStop() async {
        let fake = FakeHardware(processes: [5], devices: [])
        let queue = DispatchQueue(label: "activity-test-after-stop")
        let notified = Awaitable(0)
        let stop = observe(fake, on: queue, notified)
        await notified.wait(atLeast: 1, "the first notification")
        let token = fake.token(of: 5, kAudioProcessPropertyIsRunningInput) ?? 0

        let parked = DispatchSemaphore(value: 0)
        queue.async { parked.wait() }
        AudioActivityObserver.deliver(token: token)
        stop()
        parked.signal()
        queue.sync {}
        queue.sync {}
        #expect(notified.value == 1)

        AudioActivityObserver.deliver(token: token)
        queue.sync {}
        #expect(notified.value == 1, "the token is gone, so a late callback finds nothing")
    }

    @Test("a burst of changes costs one notification")
    func burstsCoalesce() async {
        let fake = FakeHardware(processes: [5], devices: [])
        let queue = DispatchQueue(label: "activity-test-burst")
        let notified = Awaitable(0)
        let stop = observe(fake, on: queue, notified)
        await notified.wait(atLeast: 1, "the first notification")
        let token = fake.token(of: 5, kAudioProcessPropertyIsRunningOutput) ?? 0

        let parked = DispatchSemaphore(value: 0)
        queue.async { parked.wait() }
        for _ in 0..<50 { AudioActivityObserver.deliver(token: token) }
        parked.signal()
        await notified.wait(atLeast: 2, "the burst's one notification")
        queue.sync {}
        #expect(notified.value == 2)
        stop()
    }
}
#endif
