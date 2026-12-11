import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

private struct PlainProcessor: TextPostProcessor {
    func process(_ text: String) async -> String { text }
}

/// Hears "hello", and remembers whether its take was thrown away instead of transcribed.
private actor HearingRecorder: DictationRecorder {
    private(set) var discarded = false

    func start() async throws {}
    func stopAndTranscribe() async throws -> String { "hello" }
    func stopAndDiscard() async { discarded = true }
}

private struct BusyRecorder: DictationRecorder {
    struct Busy: LocalizedError {
        var errorDescription: String? { "The microphone is in use by another app." }
    }

    func start() async throws { throw Busy() }
    func stopAndTranscribe() async throws -> String { "" }
}

@MainActor
private final class Plays {
    var sounds: [DictationSound] = []
}

@MainActor
@Suite("Dictation sounds", .serialized)
struct DictationSoundTests {
    private struct Rig {
        let controller: DictationController
        let model: AppModel
        let plays: Plays
        let inserted: CapturedInsertionStore
    }

    private func rig(mode: DictationMode = .pushToTalk, recorder: any DictationRecorder, sounds: Bool) async -> Rig {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("dictation-sounds"))
        model.settings.dictationSounds = sounds
        let plays = Plays()
        model.dictationSoundPlayer = { sound in
            plays.sounds.append(sound)
            return 0.2
        }
        let store = CapturedInsertionStore()
        let controller = DictationController()
        controller.appModel = model
        controller.speak = { _, _ in }
        controller.hotkeyFactory = { _, _ in SilentHotkeyMonitor() }
        controller.recorderFactory = { _ in recorder }
        controller.inserterFactory = { CapturingTextInserter(store: store) }
        controller.start(configuration: DictationController.Configuration(
            pipeline: DictationPipelineConfiguration(
                modelName: "openai_whisper-tiny", streamingEnabled: false, postProcessor: PlainProcessor()
            ),
            hotkeyKeyCode: 96,
            mode: mode
        ))
        await controller.monitorWork?.value
        return Rig(controller: controller, model: model, plays: plays, inserted: store)
    }

    private func dictate(_ rig: Rig, mode: DictationMode) async {
        rig.controller.simulatePress()
        await waitUntil(timeoutMs: 10_000) { rig.controller.state == .listening }
        if mode == .toggle { rig.controller.simulatePress() } else { rig.controller.simulateRelease() }
        await waitUntil(timeoutMs: 10_000) { rig.inserted.all() == ["hello"] && rig.controller.state == .idle }
    }

    @Test("sounds stay off until the switch is on")
    func offByDefault() async {
        let fresh = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("dictation-sounds-default"))
        #expect(!fresh.settings.dictationSounds)

        let silent = await rig(recorder: HearingRecorder(), sounds: false)
        await dictate(silent, mode: .pushToTalk)
        #expect(silent.plays.sounds.isEmpty)
        silent.controller.stop()
    }

    @Test("a take hears its start sound, then its finish sound once the text is in", arguments: [DictationMode.pushToTalk, .toggle])
    func startThenFinish(mode: DictationMode) async {
        let live = await rig(mode: mode, recorder: HearingRecorder(), sounds: true)
        live.controller.simulatePress()
        await waitUntil(timeoutMs: 10_000) { live.controller.state == .listening }
        #expect(live.plays.sounds == [.start])

        if mode == .toggle { live.controller.simulatePress() } else { live.controller.simulateRelease() }
        await waitUntil(timeoutMs: 10_000) { live.inserted.all() == ["hello"] && live.controller.state == .idle }
        #expect(live.plays.sounds == [.start, .finish])
        live.controller.stop()
    }

    @Test("a take that can't go on plays the failure sound")
    func failure() async {
        let live = await rig(recorder: BusyRecorder(), sounds: true)
        live.controller.simulatePress()
        await waitUntil(timeoutMs: 10_000) {
            if case .failed = live.controller.state { true } else { false }
        }

        #expect(live.plays.sounds == [.failure])
        live.controller.stop()
    }

    @Test("a take discarded with Escape plays no finish or failure sound")
    func discardedTakeStaysQuiet() async {
        let recorder = HearingRecorder()
        let live = await rig(recorder: recorder, sounds: true)
        live.controller.simulatePress()
        await waitUntil(timeoutMs: 10_000) { live.controller.state == .listening }

        live.controller.cancelDictation()
        await waitUntil(timeoutMs: 10_000) { live.controller.state == .idle }
        await waitUntil(timeoutMs: 10_000) { await recorder.discarded }

        #expect(live.plays.sounds == [.start])
        #expect(live.inserted.all().isEmpty)
        live.controller.stop()
    }

    @Test("a sound mutes the capture for its length, up to a third of a second")
    func soundArmsTheMute() async {
        let live = await rig(recorder: HearingRecorder(), sounds: true)
        live.model.dictationSoundPlayer = { _ in 5 }
        let before = ContinuousClock.now

        live.controller.playSound(.start)

        var samples = [Float](repeating: 1, count: 16_000)
        let zeroed = samples.withUnsafeMutableBufferPointer {
            live.controller.captureMute.silence($0, startingAt: before)
        }
        #expect((4_700...4_900).contains(zeroed), "a five second sound mutes 0.3 s, not five (\(zeroed) samples)")
        live.controller.stop()
    }
}
