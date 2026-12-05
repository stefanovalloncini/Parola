import Foundation
import Testing
@testable import Parola

@Suite("Dictation silence watch")
struct DictationSilenceWatchTests {
    private let start = ContinuousClock.now

    private func at(_ milliseconds: Int) -> ContinuousClock.Instant {
        start + .milliseconds(milliseconds)
    }

    private func warnings(_ readings: [(lastSound: Int?, now: Int)]) -> (warns: [Bool], heard: Bool) {
        var watch = DictationSilenceWatch(start: start)
        let warns = readings.map { watch.warns(lastSound: $0.lastSound.map(at), now: at($0.now)) }
        return (warns, watch.heard)
    }

    @Test("warns once the take has heard nothing for the window")
    func warnsAfterWindow() {
        let result = warnings([(nil, 1000), (nil, 1499), (nil, 1500), (nil, 4000)])
        #expect(result.warns == [false, false, true, true])
    }

    @Test("the first sound clears the warning for the rest of the take")
    func soundClears() {
        let result = warnings([(nil, 2000), (2100, 2250), (2100, 9000)])
        #expect(result.warns == [true, false, false])
        #expect(result.heard)
    }

    @Test("sound inside the window never warns")
    func earlySpeech() {
        let result = warnings([(600, 750), (600, 5000)])
        #expect(result.warns == [false, false])
    }

    @Test("the start sound picked up by the microphone doesn't count as sound")
    func startSoundIgnored() {
        let result = warnings([(150, 250), (150, 1500)])
        #expect(result.warns == [false, true])
        #expect(!result.heard)
    }

    @Test("the message names the microphone, or says the microphone without one")
    func message() throws {
        let bundle = Bundle.main
        #expect(DictationController.silenceMessage(microphone: "MacBook Pro Microphone", bundle: bundle) == "No sound from MacBook Pro Microphone.")
        #expect(DictationController.silenceMessage(microphone: nil, bundle: bundle) == "No sound from the microphone.")
        let it = try #require(Bundle.main.path(forResource: "it", ofType: "lproj").flatMap(Bundle.init(path:)))
        #expect(DictationController.silenceMessage(microphone: "AirPods", bundle: it) == "Nessun suono da AirPods.")
    }
}
