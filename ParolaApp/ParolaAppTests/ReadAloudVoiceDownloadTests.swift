import Foundation
import ParolaCore
import ParolaSpeech
import Testing
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("Read Aloud voice downloads")
struct ReadAloudVoiceDownloadTests {
    private let supertonic = VoiceID.neural(pack: "supertonic-3", voice: "F1")!

    private func makeModel(managed: Bool = false, acknowledged: Bool = true) -> AppModel {
        let defaults = temporaryDefaults()
        if managed { defaults.set(["disableModelDownloads": true], forKey: "com.apple.configuration.managed") }
        if acknowledged { defaults.set(true, forKey: AppModel.supertonicAcknowledgedKey) }
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("voice-download"))
        model.readAloud.mockVoice?.install(msPerUnit: 400, failAtUnit: nil)
        model.readAloud.mockVoice?.configureDownload(durationMs: 20, mode: .succeed)
        return model
    }

    private func load(_ model: AppModel, language: String = "en") {
        model.transcript = Transcript(
            segments: (0..<5).map { TranscriptSegment(id: $0, start: Double($0), end: Double($0) + 1, text: "Segment number \($0) says something.") },
            language: language,
            modelName: "stub"
        )
        model.phase = .ready
    }

    @Test("Download with the chooser open reads at once with Apple, then switches at a sentence boundary and saves the voice")
    func downloadSwitchesReading() async {
        let model = makeModel()
        load(model)
        model.presentVoiceChooser(for: .transcript)
        model.readAloud.mockVoice?.configureDownload(durationMs: 600, mode: .succeed)

        #expect(model.downloadVoice(supertonic, for: "en") == .started)
        #expect(model.readAloud.pendingVoices["en"] == supertonic)
        await waitUntil { model.readAloud.state == .reading }
        #expect(model.readAloud.voicePrompt == nil)
        #expect(model.readAloud.item?.voice == .appleAutomatic)

        await model.awaitVoiceDownload()
        #expect(model.readAloud.pendingVoices.isEmpty)
        #expect(model.settings.readAloudVoices["en"] == supertonic)
        await waitUntil { model.readAloud.item?.voice == supertonic }
        #expect(model.readAloud.activeEngine == .supertonic)
        await model.stopReading()
    }

    @Test("a download that fails clears the pending voice, keeps reading on Apple and saves nothing")
    func failedDownload() async {
        let model = makeModel()
        load(model)
        model.presentVoiceChooser(for: .transcript)
        model.readAloud.mockVoice?.configureDownload(durationMs: 100, mode: .failAt(0.5))

        model.downloadVoice(supertonic, for: "en")
        await waitUntil { model.readAloud.state == .reading }
        await model.awaitVoiceDownload()

        #expect(model.readAloud.pendingVoices.isEmpty)
        #expect(model.voiceDownloads.failures["supertonic-3"] == .failed)
        #expect(model.settings.readAloudVoices.isEmpty)
        #expect(model.readAloud.item?.voice == .appleAutomatic)
        #expect(model.readAloud.state == .reading)
        await model.stopReading()
    }

    @Test("Cancel clears the pending voice and says it was cancelled")
    func cancelledDownload() async {
        let model = makeModel()
        load(model)
        model.readAloud.mockVoice?.configureDownload(durationMs: 5_000, mode: .succeed)

        model.downloadVoice(supertonic, for: "en")
        #expect(model.voiceDownloads.isDownloading("supertonic-3"))
        model.cancelVoiceDownload()
        await model.awaitVoiceDownload()

        #expect(model.readAloud.pendingVoices.isEmpty)
        #expect(model.voiceDownloads.failures["supertonic-3"] == .cancelled)
        #expect(!model.voiceDownloads.isBusy)
        #expect(model.settings.readAloudVoices.isEmpty)
    }

    @Test("a refusal for space shows as its own failure")
    func notEnoughSpace() async {
        let model = makeModel()
        model.readAloud.mockVoice?.configureDownload(durationMs: 100, mode: .notEnoughSpace)

        model.downloadVoice(supertonic, for: "en")
        await model.awaitVoiceDownload()

        guard case .notEnoughSpace(let needed)? = model.voiceDownloads.failures["supertonic-3"] else {
            Issue.record("expected a space failure")
            return
        }
        #expect(needed > VoiceCatalog.supertonic.sizeBytes)
    }

    @Test("with no Apple voice for the language, the chooser stays open and reading starts when the download finishes")
    func noAppleVoice() async {
        let model = makeModel()
        load(model, language: "ko")
        await model.readAloud(ReadAloudRequest(kind: .transcript))
        #expect(model.readAloud.voicePrompt?.mode == .choose)
        #expect(model.readAloud.state == .idle)

        model.downloadVoice(supertonic, for: "ko")
        #expect(model.readAloud.voicePrompt != nil)
        #expect(model.readAloud.state == .idle)
        await model.awaitVoiceDownload()
        await waitUntil { model.readAloud.state == .reading }

        #expect(model.readAloud.voicePrompt == nil)
        #expect(model.readAloud.item?.voice == supertonic)
        #expect(model.settings.readAloudVoices["ko"] == supertonic)
        await model.stopReading()
    }

    @Test("the first Supertonic download waits for the licence sheet, and Cancel downloads nothing")
    func licenceGate() async {
        let model = makeModel(acknowledged: false)

        #expect(model.downloadVoice(supertonic, for: "en") == .needsAcknowledgement)
        #expect(model.voiceDownloads.acknowledgement != nil)
        #expect(!model.voiceDownloads.isBusy)

        model.answerVoiceAcknowledgement(accept: false)
        #expect(model.voiceDownloads.acknowledgement == nil)
        #expect(model.readAloud.mockVoice?.downloadStarts.isEmpty == true)
        #expect(!model.supertonicAcknowledged)

        model.downloadVoice(supertonic, for: "en")
        model.answerVoiceAcknowledgement(accept: true)
        #expect(model.supertonicAcknowledged)
        await model.awaitVoiceDownload()
        #expect(model.readAloud.mockVoice?.downloadStarts == ["supertonic-3"])
    }

    @Test("an acknowledged licence is not asked again, and a second download waits for the first")
    func oneAtATime() async {
        let model = makeModel()
        model.readAloud.mockVoice?.configureDownload(durationMs: 400, mode: .succeed)

        #expect(model.downloadVoice(supertonic, for: "en") == .started)
        #expect(model.downloadVoice(supertonic, for: "it") == .busy)
        await model.awaitVoiceDownload()
        #expect(model.downloadVoice(supertonic, for: "en") == .unavailable)
    }

    @Test("a managed Mac hides Download but keeps installed voices working")
    func managedMac() async {
        let model = makeModel(managed: true)
        load(model)

        #expect(!model.voiceDownloadsAllowed)
        #expect(model.downloadVoice(supertonic, for: "en") == .unavailable)
        #expect(model.voiceDecision(for: "en") == .read(.appleAutomatic))

        model.readAloud.mockVoice?.installPack("supertonic-3")
        model.readAloud.refreshVoices()
        #expect(model.voiceDecision(for: "en") == .chooser)
        await model.chooseVoice(supertonic, for: "en")
        await model.readAloud(ReadAloudRequest(kind: .transcript))
        await waitUntil { model.readAloud.state == .reading }
        #expect(model.readAloud.item?.voice == supertonic)
        await model.stopReading()
    }

    @Test("with nothing installed, a first Read in a language Supertonic offers opens the chooser")
    func offersOpenChooser() async {
        let model = makeModel()
        load(model)

        let refusal = await model.readAloud(ReadAloudRequest(kind: .transcript))

        #expect(refusal == .needsVoice)
        #expect(model.readAloud.voicePrompt?.mode == .choose)
    }

    @Test("an installed neural voice in a language with no Apple voice opens the chooser, never an empty sheet")
    func installedNeuralWithoutApple() async {
        let model = makeModel()
        load(model, language: "ko")
        model.readAloud.mockVoice?.installPack("supertonic-3")
        model.readAloud.refreshVoices()

        #expect(model.voiceDecision(for: "ko") == .chooser)
        await model.readAloud(ReadAloudRequest(kind: .transcript))
        #expect(model.readAloud.voicePrompt?.mode == .choose)
    }

    @Test("Delete on the pack a reading uses stops the reading, then removes the pack")
    func deleteDuringReading() async {
        let model = makeModel()
        load(model)
        model.readAloud.mockVoice?.installPack("supertonic-3")
        model.readAloud.refreshVoices()
        await model.readAloud(ReadAloudRequest(kind: .transcript), using: supertonic)
        await waitUntil { model.readAloud.state == .reading }

        await model.deleteVoicePack("supertonic-3")

        #expect(model.readAloud.state == .idle)
        #expect(model.readAloud.item == nil)
        #expect(!model.readAloud.appleInventory.installedPacks.contains("supertonic-3"))
    }

    @Test("Preview of a voice that isn't downloaded plays its bundled clip and pauses a reading")
    func previewBeforeDownload() async {
        let model = makeModel()
        load(model)
        await model.readAloud(ReadAloudRequest(kind: .transcript), using: .appleAutomatic)
        await waitUntil { model.readAloud.state == .reading }

        let started = await model.previewVoice(supertonic, language: "it")

        #expect(started)
        #expect(model.readAloud.previewing == supertonic)
        #expect(model.readAloud.state == .paused(.user))
        await model.readAloud.stopPreview()
        await model.stopReading()
    }

    @Test("a language without a clip previews in English")
    func previewFallsBackToEnglish() {
        let korean = ReadAloudVoices.neuralPreview(language: "ko-KR")
        #expect(korean.language == "en" && korean.isEnglishFallback)
        let italian = ReadAloudVoices.neuralPreview(language: "it-IT")
        #expect(italian.language == "it" && !italian.isEnglishFallback)
    }

    private let estelle = VoiceID.neural(pack: "pocket-tts-french", voice: "estelle")!

    @Test("a pack with a speed limit that renders too slowly stays installed but unused, and a faster retest frees it")
    func tooSlowPack() async {
        let model = makeModel()
        load(model, language: "fr")
        model.readAloud.mockVoice?.configureDownload(durationMs: 20, mode: .succeed, speedFactor: 1.2)
        let french = VoiceCatalog.pocketPacks[5]

        model.downloadVoice(estelle, for: "fr")
        await model.awaitVoiceDownload()

        #expect(model.readAloud.appleInventory.installedPacks.contains(french.id))
        #expect(model.voiceDownloads.isTooSlow(french))
        #expect(model.settings.readAloudVoices.isEmpty)
        #expect(model.readAloud.pendingVoices.isEmpty)

        model.readAloud.mockVoice?.configureDownload(durationMs: 20, mode: .succeed, speedFactor: 0.5)
        await model.testVoiceSpeedAgain(french)
        #expect(!model.voiceDownloads.isTooSlow(french))
        #expect(model.voiceDownloads.speeds[french.id] == 0.5)
        #expect(AppModel.storedVoiceSpeeds(in: model.defaults)[french.id] == 0.5)

        await model.deleteVoicePack(french.id)
        #expect(model.voiceDownloads.speeds[french.id] == nil)
        #expect(AppModel.storedVoiceSpeeds(in: model.defaults)[french.id] == nil)
    }

    @Test("a pack with a speed limit that keeps up is used as soon as it is ready")
    func fastEnoughPack() async {
        let model = makeModel()
        load(model, language: "fr")
        model.readAloud.mockVoice?.configureDownload(durationMs: 20, mode: .succeed, speedFactor: 0.5)

        model.downloadVoice(estelle, for: "fr")
        await model.awaitVoiceDownload()

        #expect(model.settings.readAloudVoices["fr"] == estelle)
        #expect(!model.voiceDownloads.isTooSlow(VoiceCatalog.pocketPacks[5]))
    }

    @Test("a preview of another pack takes the engine from a paused reading, which gets it back on resume")
    func previewTakesEngineFromPausedReading() async {
        let model = makeModel()
        load(model)
        let giovanni = VoiceID.neural(pack: "pocket-tts-italian", voice: "giovanni")!
        model.readAloud.mockVoice?.installPack("supertonic-3")
        model.readAloud.mockVoice?.installPack("pocket-tts-italian")
        model.readAloud.refreshVoices()
        await model.readAloud(ReadAloudRequest(kind: .transcript), using: supertonic)
        await waitUntil { model.readAloud.state == .reading }
        let reader = model.readAloud.neuralVoices.renderer(supertonic) as? MockSpeechRenderer
        #expect(await reader?.isHeld == true)

        #expect(await model.previewVoice(giovanni, language: "it"))
        #expect(await reader?.isHeld == false)

        await model.readAloud.stopPreview()
        _ = await model.readAloud.resume()
        #expect(await reader?.isHeld == true)
        await model.stopReading()
    }
}
