import Foundation
import ParolaCore
import ParolaSpeech
import Testing
@testable import Parola

@MainActor
@Suite("Read Aloud neural voice routing")
struct ReadAloudNeuralRoutingTests {
    private let supertonic = VoiceID.neural(pack: "supertonic-3", voice: "F1")!

    private func plan(voice: VoiceID, language: String = "en") -> ReadAloudController.Plan {
        var plan = ReadAloudRig.plan(language: language)
        plan.voice = voice
        return plan
    }

    @Test("a Supertonic voice with its pack installed reads through the neural renderer, with the pack's gain")
    func routesToNeuralRenderer() async {
        let rig = ReadAloudRig(installedPacks: ["supertonic-3"])
        await rig.controller.start(plan(voice: supertonic))
        await waitUntil { rig.sink.scheduledCount > 0 }

        #expect(rig.controller.activeEngine == .supertonic)
        #expect(rig.controller.item?.voice == supertonic)
        #expect(await rig.neuralRenderer.rendered.first?.voice == supertonic)
        #expect(await rig.renderer.rendered.isEmpty)
        #expect(rig.sink.gains.allSatisfy { $0 == VoiceCatalog.supertonic.gainDB })
    }

    @Test("a Supertonic voice whose pack isn't installed ends in noVoice without rendering anything")
    func missingPackIsNoVoice() async {
        let rig = ReadAloudRig(installedPacks: [])
        await rig.controller.start(plan(voice: supertonic))

        #expect(rig.controller.state == .noVoice("en"))
        #expect(await rig.neuralRenderer.rendered.isEmpty)
        #expect(await rig.renderer.rendered.isEmpty)
        #expect(rig.sink.scheduledCount == 0)
    }

    @Test("an Apple voice still reads with the Apple renderer and no gain")
    func appleUnchanged() async {
        let rig = ReadAloudRig(installedPacks: ["supertonic-3"])
        await rig.start()

        #expect(rig.controller.activeEngine == .apple)
        #expect(await rig.neuralRenderer.rendered.isEmpty)
        #expect(rig.sink.gains.allSatisfy { $0 == 0 })
    }

    @Test("a neural voice is usable only when its pack is installed and offers it for the language")
    func usability() {
        let none = AppleVoiceInventory()
        let installed = AppleVoiceInventory(installedPacks: ["supertonic-3", "pocket-tts-italian"])
        let giovanni = VoiceID.neural(pack: "pocket-tts-italian", voice: "giovanni")!
        #expect(!ReadAloudVoices.isUsable(supertonic, for: "en-GB", in: none))
        #expect(ReadAloudVoices.isUsable(supertonic, for: "en-GB", in: installed))
        #expect(!ReadAloudVoices.isUsable(supertonic, for: "zh", in: installed))
        #expect(ReadAloudVoices.isUsable(giovanni, for: "it", in: installed))
        #expect(!ReadAloudVoices.isUsable(giovanni, for: "en", in: installed))
        #expect(!ReadAloudVoices.isUsable(VoiceID.neural(pack: "supertonic-3", voice: "Z9")!, for: "en", in: installed))
    }

    @Test("a switch while a sentence plays starts the new voice at the next sentence")
    func switchWhilePlayingStartsAtNext() async {
        let rig = ReadAloudRig(installedPacks: ["supertonic-3"])
        await rig.start()

        await rig.controller.switchVoice(to: supertonic)
        await rig.finishUnit()
        await waitUntil { rig.controller.item?.voice == supertonic }

        for _ in 0..<300 where await rig.neuralRenderer.rendered.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await rig.neuralRenderer.rendered.first?.unitID == 1)
        #expect(rig.controller.item?.unitIndex == 1)
    }

    @Test("a switch while paused plays the paused sentence again in the new voice")
    func switchWhilePausedRestartsSentence() async {
        let rig = ReadAloudRig(installedPacks: ["supertonic-3"])
        await rig.start()
        await rig.finishUnit()
        await waitUntil { rig.controller.item?.unitIndex == 1 }
        await rig.controller.pause()

        await rig.controller.switchVoice(to: supertonic)
        await rig.controller.resume()
        await waitUntil { rig.controller.item?.voice == supertonic }

        for _ in 0..<300 where await rig.neuralRenderer.rendered.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await rig.neuralRenderer.rendered.first?.unitID == 1)
        #expect(rig.controller.item?.unitIndex == 1)
    }
}
