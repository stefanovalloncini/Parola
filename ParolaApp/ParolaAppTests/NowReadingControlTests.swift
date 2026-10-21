import Foundation
import ParolaCore
import Testing
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("Now Reading control")
struct NowReadingControlTests {
    @Test("it shows for every state but idle and no voice, hides during a take, and shrinks with the toolbar's room", arguments: [
        (ReadAloudController.State.idle, false, ToolbarFit.full, NowReadingLayout.hidden),
        (.noVoice("fa"), false, .full, .hidden),
        (.preparing, false, .full, .full),
        (.reading, false, .full, .full),
        (.reading, false, .compactReading, .compact),
        (.reading, false, .minimalReading, .minimal),
        (.waiting(.slow), false, .full, .full),
        (.paused(.user), false, .full, .full),
        (.paused(.media), false, .compactReading, .compact),
        (.paused(.user), false, .minimalReading, .minimal),
        (.reading, true, .full, .hidden),
        (.paused(.take), true, .minimalReading, .hidden),
        (.failed("x"), false, .full, .failed),
        (.failed("x"), false, .compactReading, .failed),
        (.failed("x"), false, .minimalReading, .failed),
        (.failed("x"), true, .full, .hidden),
    ] as [(ReadAloudController.State, Bool, ToolbarFit, NowReadingLayout)])
    func visibility(state: ReadAloudController.State, take: Bool, fit: ToolbarFit, expected: NowReadingLayout) {
        #expect(NowReadingLayout.resolve(state: state, takeActive: take, fit: fit) == expected)
    }

    @Test("the model follows a reading's life and the window's width")
    func modelLayout() async {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("now-reading"))
        model.transcript = EntryWindowTestSupport.transcript(texts: ["One two three four.", "Five six seven eight."], speakers: [])
        model.phase = .ready
        #expect(model.nowReadingLayout == .hidden)

        await model.readAloud(ReadAloudRequest(kind: .transcript))
        await waitUntil { model.readAloud.state == .reading }
        #expect(model.nowReadingLayout == .full)
        model.toolbarFit.setTier(.compactReading)
        #expect(model.nowReadingLayout == .compact)
        model.toolbarFit.setTier(.minimalReading)
        #expect(model.nowReadingLayout == .minimal)

        await model.stopReading()
        #expect(model.nowReadingLayout == .hidden)
    }

    @Test("on a narrow window the minimal item shows with the transcript toolbar up, on the entry being read and on another")
    func minimalShowsWithTheTranscriptToolbar() async throws {
        let model = EntryWindowTestSupport.makeModel("now-reading-narrow")
        let first = try await EntryWindowTestSupport.seed(
            model, texts: ["One two three four.", "Five six seven eight."], speakers: [nil, nil], audio: nil
        )
        let second = try await EntryWindowTestSupport.seed(model, texts: ["Nine ten eleven twelve."], speakers: [nil], audio: nil)
        model.loadEntry(first.id)
        await waitUntil { model.hasTranscript && model.transcriptToolbarShows }
        model.readAloud.mockVoice?.install(msPerUnit: 60_000, failAtUnit: nil)
        await model.readAloud(ReadAloudRequest(kind: .transcript))
        await waitUntil { model.readAloud.state == .reading }
        #expect(model.transcriptToolbarShows)

        model.toolbarFit.setTier(.full)
        #expect(model.nowReadingLayout == .full)
        model.toolbarFit.setTier(.compactReading)
        #expect(model.nowReadingLayout == .compact)
        model.toolbarFit.setTier(.minimalReading)
        #expect(model.nowReadingLayout == .minimal)

        model.loadEntry(second.id)
        await waitUntil { model.selectedEntryID == second.id && model.hasTranscript }
        #expect(model.transcriptToolbarShows)
        #expect(model.nowReadingLayout == .minimal)
        await model.stopReading()
        #expect(model.nowReadingLayout == .hidden)
    }

    @Test("Previous and Skip are enabled once the first sentence has started")
    func stepsEnableWhenReading() async {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("now-reading-steps"))
        model.transcript = EntryWindowTestSupport.transcript(texts: ["One two three four.", "Five six seven eight."], speakers: [])
        model.phase = .ready
        model.readAloud.mockVoice?.install(msPerUnit: 60_000, failAtUnit: nil)
        #expect(!model.readingTransport.stepEnabled)

        await model.readAloud(ReadAloudRequest(kind: .transcript))
        await waitUntil { model.readAloud.state == .reading }

        #expect(model.readAloud.sentenceStarted)
        #expect(model.readingTransport.stepEnabled)
        await model.stopReading()
        #expect(!model.readAloud.sentenceStarted)
    }

    @Test("VoiceOver hears the state with the position, in English and Italian")
    func spokenStates() throws {
        #expect(NowReadingControl.spokenState(.paused(.user), sentence: 3, of: 12) == "Paused, Sentence 3 of 12")
        #expect(NowReadingControl.spokenState(.reading, sentence: 3, of: 12) == "Playing, Sentence 3 of 12")
        #expect(NowReadingControl.spokenState(.waiting(.slow), sentence: 3, of: 12) == "Waiting for the voice, Sentence 3 of 12")
        #expect(NowReadingControl.spokenState(.preparing, sentence: 1, of: 12) == "Preparing…")
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        let italian = try #require(Bundle(path: path))
        for (key, expected) in [
            ("Paused, Sentence %lld of %lld", "In pausa, frase %1$lld di %2$lld"),
            ("Playing, Sentence %lld of %lld", "In lettura, frase %1$lld di %2$lld"),
            ("Waiting for the voice, Sentence %lld of %lld", "In attesa della voce, frase %1$lld di %2$lld"),
        ] {
            #expect(italian.localizedString(forKey: key, value: "MISSING", table: nil) == expected, "Italian for \(key)")
        }
    }

    @Test("Open selects the entry and the pane being read")
    func openSelectsEntry() async throws {
        let model = EntryWindowTestSupport.makeModel("now-reading-open")
        let first = try await EntryWindowTestSupport.seed(model, texts: ["One two three four."], speakers: [nil], audio: nil)
        let second = try await EntryWindowTestSupport.seed(model, texts: ["Five six seven eight."], speakers: [nil], audio: nil)
        model.loadEntry(first.id)
        await waitUntil { model.selectedEntryID == first.id && model.hasTranscript }
        await model.readAloud(ReadAloudRequest(kind: .transcript))
        await waitUntil { model.readAloud.state == .reading }

        model.loadEntry(second.id)
        await waitUntil { model.selectedEntryID == second.id && model.hasTranscript }
        await model.openReading()

        #expect(model.selectedEntryID == first.id)
        #expect(model.transcriptPaneMode == .transcript)
        await model.stopReading()
    }

    @Test("Open from a Summary reading selects the Summary pane; from a Transcript reading while on Chat it selects Transcript")
    func openSelectsPane() async throws {
        let model = EntryWindowTestSupport.makeModel("now-reading-pane")
        let entry = try await EntryWindowTestSupport.seed(model, texts: ["One two three four."], speakers: [nil], audio: nil)
        model.loadEntry(entry.id)
        await waitUntil { model.selectedEntryID == entry.id && model.hasTranscript }
        model.transcript?.summary = Summary(text: "The team agreed on the plan.", actionItems: ["Send the notes"])
        model.readAloud.mockVoice?.install(msPerUnit: 60_000, failAtUnit: nil)

        await model.readAloud(ReadAloudRequest(kind: .summary))
        await waitUntil { model.readAloud.state == .reading }
        model.setTranscriptPaneMode(.transcript)
        await model.openReading()
        #expect(model.transcriptPaneMode == .summary)

        await model.readAloud(ReadAloudRequest(kind: .transcript))
        await waitUntil { model.readAloud.item?.source == .transcript(fromSegment: nil) }
        model.setTranscriptPaneMode(.chat)
        #expect(model.transcriptPaneMode == .chat)
        await model.openReading()
        #expect(model.transcriptPaneMode == .transcript)
        await model.stopReading()
    }

    @Test("the model hides the control during a take and for a failed reading shows one layout at any width")
    func modelTakeAndFailure() async throws {
        let model = EntryWindowTestSupport.makeModel("now-reading-take")
        let entry = try await EntryWindowTestSupport.seed(
            model, texts: ["One two three four.", "Five six seven eight."], speakers: [nil, nil], audio: nil
        )
        model.loadEntry(entry.id)
        await waitUntil { model.hasTranscript }
        model.readAloud.mockVoice?.install(msPerUnit: 20, failAtUnit: 1)
        await model.readAloud(ReadAloudRequest(kind: .transcript))
        await waitUntil { model.readAloud.state.name == "failed" }

        #expect(model.nowReadingLayout == .failed)
        model.toolbarFit.setTier(.minimalReading)
        #expect(model.nowReadingLayout == .failed)
        model.installTestTake(source: .microphone)
        #expect(model.nowReadingLayout == .hidden)
    }

    @Test("Use Built-in Voice is offered only when the failed voice is not already the built-in one, and a built-in voice reads the language")
    func builtInOffer() async throws {
        let english = VoiceDescriptor(
            identifier: "com.example.voice", name: "Example", language: "en", quality: .default, isNovelty: false,
            isPersonal: false, family: .standard
        )
        let rig = ReadAloudRig(failAtUnit: 0, appleVoices: AppleVoiceInventory(voices: [english]))
        await rig.controller.start(ReadAloudRig.plan())
        await waitUntil { rig.controller.state.name == "failed" }
        #expect(!rig.controller.canUseBuiltInVoice)

        var other = ReadAloudRig.plan()
        other.voice = try #require(VoiceID.apple(identifier: "com.example.voice"))
        await rig.controller.start(other)
        await waitUntil { rig.controller.state.name == "failed" }
        #expect(rig.controller.canUseBuiltInVoice)

        var elsewhere = other
        elsewhere.language = "et"
        await rig.controller.start(elsewhere)
        await waitUntil { rig.controller.state.name == "failed" }
        #expect(!rig.controller.canUseBuiltInVoice)
    }

    @Test("the speed label drops trailing zeros")
    func speedLabels() {
        let english = Locale(identifier: "en_US")
        #expect(NowReadingControl.speedLabel(1, locale: english) == "1×")
        #expect(NowReadingControl.speedLabel(0.75, locale: english) == "0.75×")
        #expect(NowReadingControl.speedLabel(1.5, locale: Locale(identifier: "it_IT")) == "1,5×")
    }

    @Test("the control's strings read in English and Italian")
    func localized() throws {
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        let italian = try #require(Bundle(path: path))
        let keys: [(String, String)] = [
            ("Pause Reading", "Metti in pausa la lettura"),
            ("Resume Reading", "Riprendi la lettura"),
            ("Previous Sentence", "Frase precedente"),
            ("Skip Sentence", "Salta la frase"),
            ("Stop Reading", "Ferma la lettura"),
            ("Now Reading", "In lettura"),
            ("Now Reading: %@ · %@", "In lettura: %1$@ · %2$@"),
            ("Sentence %lld of %lld", "Frase %1$lld di %2$lld"),
            ("Use Built-in Voice", "Usa la voce integrata"),
            ("Try Again", "Riprova"),
        ]
        for (key, expected) in keys {
            #expect(italian.localizedString(forKey: key, value: "MISSING", table: nil) == expected, "Italian for \(key)")
        }
        #expect(String(localized: "Sentence \(2) of \(5)") == "Sentence 2 of 5")
    }

    @Test("getState says whether the control shows and whether the activity is held")
    func bridgeFields() async throws {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("now-reading-state"))
        model.transcript = EntryWindowTestSupport.transcript(texts: ["One two three four.", "Five six seven eight."], speakers: [])
        model.phase = .ready
        func fields() -> [String: AutomationValue] {
            guard case .object(let fields) = ParolaAutomationServer.readAloudState(model) else { return [:] }
            return fields
        }
        #expect(fields()["controlVisible"] == .bool(false))
        #expect(fields()["activityHeld"] == .bool(false))

        await model.readAloud(ReadAloudRequest(kind: .transcript))
        await waitUntil { model.readAloud.state == .reading }
        #expect(fields()["controlVisible"] == .bool(true))
        #expect(fields()["activityHeld"] == .bool(true))

        await model.pauseReading()
        #expect(fields()["controlVisible"] == .bool(true))
        #expect(fields()["activityHeld"] == .bool(false))
        await model.stopReading()
    }
}
