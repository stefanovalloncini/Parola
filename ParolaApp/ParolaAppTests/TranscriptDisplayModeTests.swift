import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Transcript display mode source of truth")
struct TranscriptDisplayModeTests {

    private func makeModel(_ defaults: UserDefaults) -> AppModel {
        AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("displaymode"))
    }

    @Test("default display mode is the continuous transcript")
    func defaultsToTranscript() {
        let model = makeModel(temporaryDefaults())
        #expect(model.settings.transcriptDisplayMode == .transcript)
    }

    @Test("setting the mode persists to the model's defaults under transcriptDisplayMode")
    func writePersists() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)

        model.settings.transcriptDisplayMode = .segments

        #expect(model.settings.transcriptDisplayMode == .segments)
        #expect(defaults.string(forKey: "transcriptDisplayMode") == TranscriptDisplayMode.segments.rawValue)
    }

    @Test("View ▸ Paragraphs and Segments pick the layout and bring the transcript forward")
    func layoutCommandsShowTheTranscript() {
        let model = makeModel(temporaryDefaults())
        model.transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "hello")],
            language: "en",
            modelName: "stub"
        )
        model.transcriptPaneMode = .summary

        model.showTranscriptLayout(.segments)
        #expect(model.settings.transcriptDisplayMode == .segments)
        #expect(model.transcriptPaneMode == .transcript)

        model.showTranscriptLayout(.transcript)
        #expect(model.settings.transcriptDisplayMode == .transcript)
    }

    @Test("a persisted value is read back at bootstrap")
    func readsPersistedValueOnInit() {
        let defaults = temporaryDefaults()
        defaults.set(TranscriptDisplayMode.segments.rawValue, forKey: "transcriptDisplayMode")

        let model = makeModel(defaults)

        #expect(model.settings.transcriptDisplayMode == .segments)
    }

    @Test("reloadSettings reflects an external default write into the live property")
    func externalWriteReflectsAfterReload() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        #expect(model.settings.transcriptDisplayMode == .transcript)

        defaults.set(TranscriptDisplayMode.segments.rawValue, forKey: "transcriptDisplayMode")
        model.reloadSettings()

        #expect(model.settings.transcriptDisplayMode == .segments)
    }

    @Test("an unknown persisted value falls back to the continuous transcript")
    func unknownRawFallsBack() {
        let defaults = temporaryDefaults()
        defaults.set("garbage", forKey: "transcriptDisplayMode")

        let model = makeModel(defaults)

        #expect(model.settings.transcriptDisplayMode == .transcript)
    }

    @Test("a layout other than Paragraphs ends editing, and Paragraphs leaves it alone")
    func leavingParagraphsEndsEditing() {
        let model = makeModel(temporaryDefaults())
        model.isEditingTranscriptText = true

        model.settings.transcriptDisplayMode = .segments
        #expect(!model.isEditingTranscriptText)

        model.settings.transcriptDisplayMode = .transcript
        model.isEditingTranscriptText = true
        model.settings.transcriptDisplayMode = .transcript
        #expect(model.isEditingTranscriptText)
    }

    @Test("writing the layout that is already set still ends editing when it is not Paragraphs")
    func rewritingSegmentsEndsEditing() {
        let model = makeModel(temporaryDefaults())
        model.settings.transcriptDisplayMode = .segments
        model.isEditingTranscriptText = true

        model.settings.transcriptDisplayMode = .segments

        #expect(!model.isEditingTranscriptText)
    }

    private func modelReading() async -> AppModel {
        let model = makeModel(temporaryDefaults())
        model.transcript = Transcript(
            segments: (0..<4).map { TranscriptSegment(id: $0, start: Double($0), end: Double($0) + 1, text: "Segment \($0) says something.") },
            language: "en", modelName: "stub"
        )
        model.phase = .ready
        model.readAloud.transcriptViewShown(entryKey: "entry")
        model.readAloud.mockVoice?.install(msPerUnit: 60_000, failAtUnit: nil)
        await model.readAloud(ReadAloudRequest(kind: .transcript))
        await waitUntil { model.readAloud.state == .reading }
        return model
    }

    @Test("a change of layout lets the view's hide and show pass without ending the reading's follow")
    func changingLayoutKeepsFollowing() async {
        let model = await modelReading()
        #expect(model.readAloud.isFollowing)

        model.settings.transcriptDisplayMode = .segments
        model.readAloud.transcriptViewHidden()
        model.readAloud.transcriptViewShown(entryKey: "entry")

        #expect(model.readAloud.isFollowing)
        await model.stopReading()
    }

    @Test("writing the layout that is already set arms no swap, so a hide and show ends the follow")
    func rewritingLayoutArmsNoSwap() async {
        let model = await modelReading()
        #expect(model.readAloud.isFollowing)

        model.settings.transcriptDisplayMode = .transcript
        model.readAloud.transcriptViewHidden()
        model.readAloud.transcriptViewShown(entryKey: "entry")

        #expect(!model.readAloud.isFollowing)
        await model.stopReading()
    }
}
