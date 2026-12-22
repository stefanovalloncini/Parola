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

    @Test("the clip's loudness fits any number of bars, each as loud as its loudest moment")
    func barsFitTheTimeline() throws {
        for script in try bothScripts() {
            for count in [40, 106, 300] {
                let bars = script.bars(count)
                #expect(bars.count == count)
                #expect(bars.max() == script.levels.max().map { CGFloat($0) })
            }
        }
        #expect(DemoScript.placeholder.bars(5) == [0, 0, 0, 0, 0])
        #expect(DemoScript.placeholder.spokenWords.first == "This")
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
