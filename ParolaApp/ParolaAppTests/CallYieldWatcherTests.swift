import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Call yield watcher")
struct CallYieldWatcherTests {
    private final class FakeAudio: @unchecked Sendable {
        // Touched only from the main-actor test body and the main-actor watcher.
        var observing = 0
        var stops = 0
        var processes: [AudioProcessInfo] = []
    }

    private static let ownPID: Int32 = 100
    private static let caller = AudioProcessInfo(pid: 300, bundleID: nil, runsInput: true, runsOutput: true)

    private func makeWatcher(_ yield: CallYield, _ audio: FakeAudio) -> CallYieldWatcher {
        CallYieldWatcher(
            yield: yield, ownPID: Self.ownPID, snapshot: { audio.processes },
            observe: { _, _ in
                audio.observing += 1
                return { audio.stops += 1 }
            }
        )
    }

    @Test("it listens to Core Audio only while a run decodes")
    func listensOnlyWhileDecoding() {
        let audio = FakeAudio()
        let watcher = makeWatcher(CallYield(), audio)
        #expect(!watcher.isListening)
        watcher.runsChanged(decoding: true)
        watcher.runsChanged(decoding: true)
        #expect(watcher.isListening)
        #expect(audio.observing == 1)
        watcher.runsChanged(decoding: false)
        #expect(!watcher.isListening)
        #expect(audio.stops == 1)
    }

    @Test("another app on the microphone past the settle slows the run, and the run's end lets the call go")
    func callSlowsUntilTheRunEnds() {
        let yield = CallYield()
        let watcher = makeWatcher(yield, FakeAudio())
        watcher.runsChanged(decoding: true)
        let t0 = ContinuousClock.now
        watcher.ingest([Self.caller], at: t0)
        #expect(!yield.current.callActive, "not before the settle")
        watcher.ingest([Self.caller], at: t0.advanced(by: .seconds(3)))
        #expect(yield.current.callActive)
        watcher.runsChanged(decoding: false)
        #expect(!yield.current.callActive)
    }

    @Test("Parola's own recording is no call")
    func ownRecordingIsNoCall() {
        let yield = CallYield()
        let watcher = makeWatcher(yield, FakeAudio())
        watcher.runsChanged(decoding: true)
        let own = AudioProcessInfo(pid: Self.ownPID, bundleID: "app.parola.ParolaApp", runsInput: true, runsOutput: false)
        let t0 = ContinuousClock.now
        watcher.ingest([own], at: t0)
        watcher.ingest([own], at: t0.advanced(by: .seconds(30)))
        #expect(!yield.current.callActive)
    }

    @Test("the model shows a run slowed only while a call is on and a run decodes")
    func modelMirrorsTheYield() async {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("call-yield"))
        let yield = CallYield()
        model.callYield = yield
        model.beginCallYield(listens: false)
        yield.setCallActive(true)
        model.callYieldChanged()
        #expect(!model.runsSlowedForCall, "no run decodes")
        await yield.during {
            model.callYieldChanged()
            #expect(model.runsSlowedForCall)
        }
        model.callYieldChanged()
        #expect(!model.runsSlowedForCall)
        yield.observe(nil)
    }

    @Test("a running row says it is slowed for the call; a waiting or finished one doesn't")
    func rowSaysSlowed() {
        let running = BatchJobStatus.text(status: .transcribing, progress: 0.42, error: nil, segmentCount: 0, slowedForCall: true)
        #expect(running == "Transcribing · 42% · Slowed down during your call")
        #expect(BatchJobStatus.text(status: .pending, progress: 0, error: nil, segmentCount: 0, slowedForCall: true) == "Queued")
        #expect(BatchJobStatus.text(status: .transcribing, progress: 0.42, error: nil, segmentCount: 0) == "Transcribing · 42%")
    }
}
