import Foundation
import Testing
@testable import ParolaCore

@Suite("Live speaker name carry")
struct LiveSpeakerNameCarryTests {
    private func turn(_ start: Double, _ end: Double, _ speaker: String?) -> TranscriptSegment {
        TranscriptSegment(id: Int(start * 10), start: start, end: end, text: "words", speaker: speaker)
    }

    @Test("a name goes to the full-pass speaker that holds most of its time")
    func clearMajorityCarries() {
        let live = [turn(0, 10, "Anna"), turn(10, 20, "Speaker 3"), turn(20, 30, "Anna")]
        let full = [turn(0, 9, "Speaker 1"), turn(9, 21, "Speaker 2"), turn(21, 30, "Speaker 1")]
        let carried = LiveSpeakerNameCarry.carry(["Anna"], from: live, to: full)
        #expect(carried == ["Speaker 1": "Anna"])
    }

    @Test("a name split across two full-pass speakers is not guessed")
    func splitSpeakerDoesNotCarry() {
        let live = [turn(0, 10, "Anna"), turn(10, 20, "Anna")]
        let full = [turn(0, 11, "Speaker 1"), turn(11, 20, "Speaker 2")]
        #expect(LiveSpeakerNameCarry.carry(["Anna"], from: live, to: full).isEmpty)
    }

    @Test("a second speaker above 30 % stops the carry even past 60 %")
    func strongRivalStopsTheCarry() {
        let live = [turn(0, 10, "Anna")]
        let full = [turn(0, 6.2, "Speaker 1"), turn(6.2, 10, "Speaker 2")]
        #expect(LiveSpeakerNameCarry.carry(["Anna"], from: live, to: full).isEmpty)
    }

    @Test("two names that land on one speaker both stay off it")
    func twoNamesNeverShareASpeaker() {
        let live = [turn(0, 10, "Anna"), turn(10, 20, "Bruno"), turn(20, 30, "Carla")]
        let full = [turn(0, 20, "Speaker 1"), turn(20, 30, "Speaker 2")]
        let carried = LiveSpeakerNameCarry.carry(["Anna", "Bruno", "Carla"], from: live, to: full)
        #expect(carried == ["Speaker 2": "Carla"])
    }

    @Test("the Me side is left alone")
    func meIsLeftAlone() {
        let live = [turn(0, 10, "Anna"), turn(10, 20, "Bruno")]
        let full = [turn(0, 10, "Me"), turn(10, 20, "Speaker 1")]
        let carried = LiveSpeakerNameCarry.carry(["Anna", "Bruno"], from: live, to: full, leaving: ["Me"])
        #expect(carried == ["Speaker 1": "Bruno"])
    }

    @Test("an empty full pass carries nothing")
    func emptyFullPassCarriesNothing() {
        let live = [turn(0, 10, "Anna")]
        #expect(LiveSpeakerNameCarry.carry(["Anna"], from: live, to: []).isEmpty)
        #expect(LiveSpeakerNameCarry.carry(["Anna"], from: live, to: [turn(0, 10, nil)]).isEmpty)
    }
}
