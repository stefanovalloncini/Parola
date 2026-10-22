import Foundation
import Testing
import ParolaCore
import ParolaSpeech
@testable import Parola

@MainActor
@Suite("Introduction demo clip")
struct DemoScriptTests {

    private func clip(_ languages: [String]) throws -> DemoClip {
        try #require(DemoClip.bundled(preferredLanguages: languages, bundle: .main))
    }

    private func bothScripts() throws -> [DemoScript] {
        [try clip(["en-US"]).script, try clip(["it-IT"]).script]
    }

    @Test("both bundled clips decode")
    func bundledClipsDecode() throws {
        for script in try bothScripts() {
            #expect(!script.text.isEmpty)
            #expect(!script.speaker.isEmpty)
            #expect(script.words.count > 5)
            #expect(script.duration > 1)
            #expect(script.levelRate == 20)
        }
    }

    @Test("the words run forward and stay inside the clip")
    func wordsStayInsideTheClip() throws {
        for script in try bothScripts() {
            var previous = -1.0
            for word in script.words {
                #expect(word.start >= previous)
                #expect(word.start <= word.end)
                #expect(word.end <= script.duration)
                previous = word.start
            }
        }
    }

    @Test("the level track covers the clip")
    func levelsCoverTheClip() throws {
        for script in try bothScripts() {
            let expected = script.duration * script.levelRate
            #expect(abs(Double(script.levels.count) - expected) <= 2)
            #expect(script.levels.allSatisfy { $0 >= 0 && $0 <= 1 })
        }
    }

    @Test("the reveal starts empty, follows the words and ends whole")
    func visibleWordCountFollowsTheClock() throws {
        for script in try bothScripts() {
            try #require(script.words.count > 3)
            #expect(script.visibleWordCount(at: -1) == 0)
            #expect(script.visibleWordCount(at: script.duration + 1) == script.words.count)
            let t = script.words[3].start
            #expect(script.visibleWordCount(at: t) == script.words.filter { $0.start <= t }.count)
        }
    }

    @Test("the waveform window scrolls with the clip and pads the head with silence")
    func levelWindowScrolls() throws {
        for script in try bothScripts() {
            try #require(script.levels.count > 60)
            let opening = script.levels(window: 48, endingAt: 0)
            #expect(opening.count == 48)
            #expect(opening.dropLast().allSatisfy { $0 == 0 })
            #expect(opening.last == script.levels[0])

            let later = script.levels(window: 48, endingAt: 3)
            #expect(later.count == 48)
            #expect(later == Array(script.levels[(60 - 47)...60]))

            #expect(script.levels(window: 48, endingAt: -1).allSatisfy { $0 == 0 })
            #expect(script.levels(window: 48, endingAt: script.duration + 5).allSatisfy { $0 == 0 })
        }
    }

    @Test("the demo plays on the first visit only")
    func autoplaysOnce() {
        #expect(DemoPlayback.autoplays(hasPlayed: false, hasPlayer: true))
        #expect(!DemoPlayback.autoplays(hasPlayed: true, hasPlayer: true))
        #expect(!DemoPlayback.autoplays(hasPlayed: false, hasPlayer: false))
        #expect(!DemoPlayback.autoplays(hasPlayed: true, hasPlayer: false))
    }

    @Test("a fresh stage has a silent, unsettled clip ready")
    func freshPlayback() {
        let demo = DemoPlayback()
        #expect(demo.player != nil)
        #expect(!demo.hasPlayed)
        #expect(!demo.isSettled)
        #expect(demo.autoplays)
        #expect(demo.script.words.count > 5)
        demo.stop()
        #expect(!demo.isSettled)
    }

    @Test("silence leaves every brand bar at nothing")
    func barLevelsInSilence() throws {
        for script in try bothScripts() {
            #expect(script.barLevels(at: -5) == Array(repeating: 0, count: 9))
            #expect(script.barLevels(at: script.duration + 5) == Array(repeating: 0, count: 9))
        }
        #expect(DemoScript.placeholder.barLevels(at: 1) == Array(repeating: 0, count: 9))
    }

    @Test("the centre bar is the level now and the others lag outward")
    func barLevelsRippleOutward() {
        let rising = DemoScript(
            text: "x",
            speaker: "Speaker 1",
            duration: 1,
            levelRate: 20,
            levels: (0..<20).map { Float($0) / 20 },
            words: []
        )
        let bars = rising.barLevels(at: 0.5)
        #expect(bars.count == 9)
        #expect(bars[4] == rising.level(at: 0.5))
        #expect(bars[3] == bars[5])
        #expect(bars[2] == bars[6])
        #expect(bars[1] == bars[7])
        #expect(bars[0] == bars[8])
        #expect(bars[0] == rising.level(at: 0.3))
        #expect(bars[4] > bars[3])
        #expect(bars[3] > bars[2])
    }

    @Test("a longer lag reaches further back in the clip")
    func barLevelsLag() {
        let rising = DemoScript(
            text: "x",
            speaker: "Speaker 1",
            duration: 2,
            levelRate: 20,
            levels: (0..<40).map { Float($0) / 40 },
            words: []
        )
        #expect(rising.barLevels(at: 1, lagPerBar: 0.1)[0] == rising.level(at: 0.6))
        #expect(rising.barLevels(at: 1, lagPerBar: 0)[0] == rising.level(at: 1))
    }

    @Test("a time outside the clip has no level")
    func levelOutsideTheClip() throws {
        for script in try bothScripts() {
            #expect(script.level(at: -1) == 0)
            #expect(script.level(at: -0.05) == 0)
            #expect(script.level(at: script.duration + 5) == 0)
            #expect(script.level(at: script.duration / 2) >= 0)
        }
    }

    @Test("Italian readers get the Italian clip, everyone else the English one")
    func languagePick() throws {
        #expect(try clip(["it-IT"]).audioURL.lastPathComponent == "demo-it.m4a")
        #expect(try clip(["en-US"]).audioURL.lastPathComponent == "demo-en.m4a")
        #expect(try clip(["fr-FR"]).audioURL.lastPathComponent == "demo-en.m4a")
        #expect(try clip([]).audioURL.lastPathComponent == "demo-en.m4a")
    }

    @Test("each bundled clip was read by its language's Pocket voice")
    func clipsAreReadByPocketVoices() throws {
        for (languages, expectedPack) in [(["en-US"], "pocket-tts-english"), (["it-IT"], "pocket-tts-italian")] {
            let script = try clip(languages).script
            let voice = try #require(script.voice)
            let pack = try #require(VoiceCatalog.pack(for: voice))
            #expect(pack.id == expectedPack)
            #expect(pack.engine == .pocket)
            #expect(script.voiceCredit != nil)
        }
    }

    @Test("the player opens the bundled clip and the mute chip drives its volume")
    func playerMutes() throws {
        for languages in [["en-US"], ["it-IT"]] {
            let player = try DemoPlayer(url: try clip(languages).audioURL)
            #expect(player.volume == 1)
            #expect(!player.isPlaying)
            #expect(!player.isFinished)
            player.isMuted = true
            #expect(player.volume == 0)
            player.isMuted = false
            #expect(player.volume == 1)

            let silent = try DemoPlayer(url: try clip(languages).audioURL, silent: true)
            #expect(silent.volume == 0)
            silent.isMuted = true
            #expect(silent.volume == 0)
            silent.isMuted = false
            #expect(silent.volume == 0)
        }
    }
}
