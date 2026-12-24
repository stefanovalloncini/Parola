import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@Suite("Recording session")
struct RecordingSessionTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func session(streaming: Bool = false) -> RecordingSession {
        RecordingSession(takeID: 1, source: .microphone, category: .transcription, title: "Recording 30 Sep",
                         isStreaming: streaming, arming: .startingCapture)
    }

    @Test("the clock starts at the first captured buffer, not at the request")
    func clockStartsAtCapture() {
        var take = session()
        #expect(take.elapsed(at: t0.addingTimeInterval(5)) == 0)
        let started = take.markCapturing(at: t0.addingTimeInterval(2))
        #expect(started)
        #expect(take.elapsed(at: t0.addingTimeInterval(5)) == 3)
        let startedAgain = take.markCapturing(at: t0.addingTimeInterval(4))
        #expect(!startedAgain)
        #expect(take.elapsed(at: t0.addingTimeInterval(5)) == 3)
    }

    @Test("paused time never counts, however many pauses")
    func pausesAddUp() {
        var take = session()
        _ = take.markCapturing(at: t0)
        let paused1 = take.pause(at: t0.addingTimeInterval(10))
        #expect(paused1)
        #expect(take.elapsed(at: t0.addingTimeInterval(25)) == 10)
        let resumed1 = take.resume(at: t0.addingTimeInterval(30))
        #expect(resumed1)
        let paused2 = take.pause(at: t0.addingTimeInterval(40))
        #expect(paused2)
        let resumed2 = take.resume(at: t0.addingTimeInterval(100))
        #expect(resumed2)
        #expect(take.elapsed(at: t0.addingTimeInterval(110)) == 30)
        #expect(take.pauses == [10, 20])
    }

    @Test("a clock put right in the middle of a take changes neither its time nor where its markers and pauses fall")
    func clockSetDuringTheTake() {
        let year: TimeInterval = 365 * 86_400
        var take = session()
        _ = take.markCapturing(at: t0)
        take.clockMoved(by: -year)
        #expect(take.elapsed(at: t0.addingTimeInterval(60 - year)) == 60)
        #expect(take.addMarker(at: t0.addingTimeInterval(70 - year)) == 70)
        _ = take.pause(at: t0.addingTimeInterval(80 - year))
        take.clockMoved(by: year)
        _ = take.resume(at: t0.addingTimeInterval(100))
        #expect(take.elapsed(at: t0.addingTimeInterval(110)) == 90)
    }

    @Test("the clock's watch tells a clock set back and forward once each, small steps once they add up, and nothing while the two agree")
    func clockWatchTellsJumps() {
        let steady = TestClock()
        var watch = TakeClockWatch(beside: steady, wall: t0)
        func jump(_ wall: TimeInterval, after seconds: Int) -> TimeInterval? {
            steady.advance(by: .seconds(seconds))
            return watch.jump(wall: t0.addingTimeInterval(wall)).map { ($0 * 10).rounded() / 10 }
        }
        #expect(jump(60, after: 60) == nil)
        #expect(jump(61 - 3_600, after: 1) == -3_600)
        #expect(jump(62 - 3_600, after: 1) == nil)
        #expect(jump(63, after: 1) == 3_600)
        #expect(jump(73.2, after: 10) == nil)
        #expect(jump(83.4, after: 10) == 0.4)
    }

    @Test("pause, resume and stop only apply where they make sense")
    func invalidTransitions() {
        var take = session()
        let pausedWhileArming = take.pause(at: t0)
        #expect(!pausedWhileArming)
        _ = take.markCapturing(at: t0)
        let resumedWhileRecording = take.resume(at: t0.addingTimeInterval(1))
        #expect(!resumedWhileRecording)
        let finished = take.finish(at: t0.addingTimeInterval(5))
        #expect(finished)
        let pausedAfterFinish = take.pause(at: t0.addingTimeInterval(6))
        #expect(!pausedAfterFinish)
        let finishedAgain = take.finish(at: t0.addingTimeInterval(7))
        #expect(!finishedAgain)
    }

    @Test("stopping while paused freezes the clock at the pause")
    func stopWhilePaused() {
        var take = session()
        _ = take.markCapturing(at: t0)
        _ = take.pause(at: t0.addingTimeInterval(12))
        let finished = take.finish(at: t0.addingTimeInterval(60))
        #expect(finished)
        #expect(take.elapsed(at: t0.addingTimeInterval(600)) == 12)
        #expect(take.state == .finishing)
    }

    @Test("markers land on the take's own timeline and a double press is one marker")
    func markers() {
        var take = session()
        _ = take.markCapturing(at: t0)
        #expect(take.addMarker(at: t0.addingTimeInterval(5)) == 5)
        _ = take.pause(at: t0.addingTimeInterval(8))
        _ = take.resume(at: t0.addingTimeInterval(20))
        #expect(take.addMarker(at: t0.addingTimeInterval(22)) == 10)
        #expect(take.addMarker(at: t0.addingTimeInterval(22.4)) == nil)
        #expect(take.markers == [5, 10])
    }

    @Test("a marker keeps its label through a pause, a blank label is none, and a labelled press inside the dedupe window adds nothing")
    func labelledMarkers() {
        var take = session()
        _ = take.markCapturing(at: t0)
        #expect(take.addMarker(at: t0.addingTimeInterval(5), label: "Decision") == 5)
        #expect(take.addMarker(at: t0.addingTimeInterval(5.6), label: "Question") == nil)
        _ = take.pause(at: t0.addingTimeInterval(8))
        #expect(take.addMarker(at: t0.addingTimeInterval(9), label: " Action item ") == 8)
        _ = take.resume(at: t0.addingTimeInterval(20))
        #expect(take.addMarker(at: t0.addingTimeInterval(22), label: "  ") == 10)
        #expect(take.markers == [5, 8, 10])
        #expect(take.markerLabels == ["Decision", "Action item", nil])
        #expect(take.newestMarkerLabel == nil)
        #expect(take.addMarker(at: t0.addingTimeInterval(30)) == 18)
        #expect(take.markerLabels == ["Decision", "Action item", nil, nil])
    }

    @Test("an arming take can't be marked, and its count-in can advance")
    func arming() {
        var take = RecordingSession(takeID: 2, source: .systemAudio, category: .meeting, title: "Meeting",
                                    isStreaming: false, arming: .countIn(remaining: 3))
        #expect(take.isArming)
        let armed = take.arm(.countIn(remaining: 2))
        #expect(armed)
        #expect(take.addMarker(at: t0) == nil)
        let started = take.markCapturing(at: t0)
        #expect(started)
        let armedAfterCapture = take.arm(.startingCapture)
        #expect(!armedAfterCapture)
    }

    @Test("done and failed are final")
    func endStates() {
        var take = session()
        _ = take.markCapturing(at: t0)
        _ = take.finish(at: t0.addingTimeInterval(3))
        let transcribing1 = take.transcribing(progress: 0.4)
        #expect(transcribing1)
        take.land(entryID: "E1")
        #expect(take.state == .done(entryID: "E1"))
        let transcribing2 = take.transcribing(progress: 0.9)
        #expect(!transcribing2)
        take.fail("late")
        #expect(take.state == .done(entryID: "E1"))
    }

    @Test("a failure during capture keeps the length recorded so far")
    func failureKeepsLength() {
        var take = session()
        _ = take.markCapturing(at: t0)
        take.fail("The microphone stopped.")
        #expect(take.isOver)
        #expect(take.elapsed(at: t0.addingTimeInterval(1)) >= 0)
    }

    @Test("a failure stops the clock where the take was, paused or not, and never restarts a stopped one")
    func failureFreezesTheClock() {
        var recording = session()
        _ = recording.markCapturing(at: t0)
        recording.fail("The microphone stopped.", at: t0.addingTimeInterval(7))
        #expect(recording.elapsed(at: t0.addingTimeInterval(60)) == 7)

        var paused = session()
        _ = paused.markCapturing(at: t0)
        _ = paused.pause(at: t0.addingTimeInterval(4))
        paused.fail("The disk is full.", at: t0.addingTimeInterval(30))
        #expect(paused.elapsed(at: t0.addingTimeInterval(60)) == 4)

        var finished = session()
        _ = finished.markCapturing(at: t0)
        _ = finished.finish(at: t0.addingTimeInterval(9))
        finished.fail("The transcription failed.", at: t0.addingTimeInterval(50))
        #expect(finished.elapsed(at: t0.addingTimeInterval(60)) == 9)

        var arming = session()
        arming.fail("Nothing was recorded.", at: t0.addingTimeInterval(3))
        #expect(arming.elapsed(at: t0.addingTimeInterval(60)) == 0)
    }

    @Test("a take that lands while it still captures stops its clock there")
    func landingFreezesTheClock() {
        var recording = session()
        _ = recording.markCapturing(at: t0)
        recording.land(entryID: "E1", at: t0.addingTimeInterval(5))
        #expect(recording.state == .done(entryID: "E1"))
        #expect(recording.elapsed(at: t0.addingTimeInterval(60)) == 5)

        var finished = session()
        _ = finished.markCapturing(at: t0)
        _ = finished.finish(at: t0.addingTimeInterval(9))
        finished.land(entryID: nil, at: t0.addingTimeInterval(40))
        finished.land(entryID: "E2", at: t0.addingTimeInterval(50))
        #expect(finished.elapsed(at: t0.addingTimeInterval(60)) == 9)
    }
}
