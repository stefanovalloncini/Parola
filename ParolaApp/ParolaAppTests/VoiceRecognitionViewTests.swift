import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
enum VoiceViewSupport {
    /// An open entry whose Speaker 1 Parola named Anna by voice; Speaker 2 is nobody yet.
    /// The model holds `undo` weakly, so the caller keeps it.
    static func namedByVoice(_ label: String, undo: UndoManager? = nil) async throws -> (AppModel, Person) {
        let (model, fake) = VoiceTestSupport.makeModel(label)
        model.undoManager = undo
        let anna = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        fake.hear("Speaker 1", as: VoiceTestSupport.voice(1))
        fake.hear("Anna", as: VoiceTestSupport.voice(1))
        model.transcript = VoiceTestSupport.transcript()
        _ = try await model.land(RunLanding(
            kind: .file, transcript: VoiceTestSupport.transcript(), audioSource: try VoiceTestSupport.audioFile()
        )).value
        await model.awaitLandingSteps()
        await model.awaitVoiceWork()
        try #require(model.openEntryVoiceNames[anna.id] != nil)
        return (model, anna)
    }

    /// The hosted view after a run loop turn, so a change the model made is drawn.
    static func elements(in hosted: HostedWindow) -> [HostedAccessibility.Element] {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        hosted.host.layoutSubtreeIfNeeded()
        return HostedAccessibility.elements(in: hosted.host)
    }

    static func leaf(_ suffix: String, in elements: [HostedAccessibility.Element]) -> HostedAccessibility.Element? {
        elements.first { $0.identifier?.hasSuffix(suffix) == true }
    }

    /// What VoiceOver reads for an element; a menu button carries its name as an attributed title.
    static func spoken(_ element: HostedAccessibility.Element?) -> String? {
        guard let element else { return nil }
        if let name = element.name { return name }
        guard element.object.responds(to: NSSelectorFromString("accessibilityTitle")) else { return nil }
        let title = element.object.value(forKey: "accessibilityTitle")
        return (title as? NSAttributedString)?.string ?? title as? String
    }
}

@MainActor
@Suite("Voice names in the transcript", .serialized)
struct VoiceNameViewTests {

    private func row(_ model: AppModel, label: String, locale: Locale = Locale(identifier: "en_US")) -> HostedWindow {
        HostedWindow(
            SpeakerPersonRow(label: label, segmentCount: 2)
                .padding(.horizontal, DS.Spacing.medium)
                .environment(model)
                .environment(\.locale, locale),
            width: MainWindowLayout.inspectorWidth, height: 120
        )
    }

    private func turnHeader(_ model: AppModel, label: String) -> HostedWindow {
        HostedWindow(
            TurnHeader(
                host: .main(model), heading: ContinuousChunks.Heading(label: label, start: 0), speaker: label,
                firstSegmentID: 0, copyText: { "" }, isAssigning: .constant(false), onRenameLabel: { _ in }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(model),
            width: 600, height: 80
        )
    }

    @Test("a speaker named by voice reads Named by voice with its name, and Confirm leaves an ordinary named speaker")
    func rowConfirm() async throws {
        let (model, anna) = try await VoiceViewSupport.namedByVoice("vrd-row-confirm")
        let hosted = row(model, label: "Anna")
        defer { hosted.close() }
        let before = VoiceViewSupport.elements(in: hosted)
        let menu = try #require(VoiceViewSupport.leaf("Inspector.Menu.Person", in: before))
        #expect(VoiceViewSupport.spoken(menu) == "Anna, Named by voice, 2 segments")

        #expect(HostedAccessibility.press(endingWith: "Inspector.Button.ConfirmVoiceName", in: hosted.host))
        let confirmed = await waitUntil { model.openEntryVoiceNames.isEmpty }
        #expect(confirmed)
        await model.awaitVoiceWork()

        let after = VoiceViewSupport.elements(in: hosted)
        #expect(VoiceViewSupport.leaf("Inspector.Button.ConfirmVoiceName", in: after) == nil)
        #expect(VoiceViewSupport.spoken(VoiceViewSupport.leaf("Inspector.Menu.Person", in: after)) == "Anna, 2 segments")
        #expect(model.peopleController.speakerAssignments == ["Anna": anna.id])
    }

    @Test("Not Them from the row puts the old label back and undoes as Not Them")
    func rowNotThem() async throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let (model, _) = try await VoiceViewSupport.namedByVoice("vrd-row-notthem", undo: undo)
        let hosted = row(model, label: "Anna")
        defer { hosted.close() }
        _ = VoiceViewSupport.elements(in: hosted)

        #expect(HostedAccessibility.press(endingWith: "Inspector.Button.NotThem", in: hosted.host))
        let restored = await waitUntil { model.transcript?.uniqueSpeakers.contains("Speaker 1") == true }
        #expect(restored)
        await model.awaitVoiceWork()

        #expect(model.openEntryVoiceNames.isEmpty)
        #expect(model.peopleController.speakerAssignments.isEmpty)
        #expect(undo.undoActionName == "Not Them")
    }

    @Test("the answers stay whole inside the inspector's margin, on a line under the name", arguments: ["en_US", "it_IT"])
    func answersFit(_ identifier: String) async throws {
        let locale = Locale(identifier: identifier)
        let (model, _) = try await VoiceViewSupport.namedByVoice("vrd-row-fit")
        let hosted = row(model, label: "Anna", locale: locale)
        defer { hosted.close() }
        let elements = VoiceViewSupport.elements(in: hosted)
        let menu = try #require(VoiceViewSupport.leaf("Inspector.Menu.Person", in: elements))
        let rightEdge = hosted.window.frame.maxX - DS.Spacing.medium + 0.5
        var frames: [CGRect] = []
        for (leaf, title) in [("Inspector.Button.ConfirmVoiceName", "Confirm"), ("Inspector.Button.NotThem", "Not Them")] {
            let button = try #require(VoiceViewSupport.leaf(leaf, in: elements), "\(leaf)")
            let whole = NSHostingView(rootView: Text(LocalizedStringKey(title)).font(DS.Font.secondary).environment(\.locale, locale))
                .fittingSize
            #expect(button.frame.width >= whole.width - 0.5, "\(title) is \(button.frame.width) pt of \(whole.width)")
            #expect(button.frame.maxX <= rightEdge, "\(title) ends \(button.frame.maxX - rightEdge) pt past the margin")
            #expect(button.frame.maxY <= menu.frame.minY + 0.5, "\(title) is not under the name")
            frames.append(button.frame)
        }
        let apart = !frames[0].intersects(frames[1])
        #expect(apart, "Confirm and Not Them overlap")
    }

    @Test("a speaker nobody named by voice shows no mark and no answers")
    func plainSpeakerHasNoMark() async throws {
        let (model, _) = try await VoiceViewSupport.namedByVoice("vrd-row-plain")
        let hosted = row(model, label: "Speaker 2")
        defer { hosted.close() }
        let elements = VoiceViewSupport.elements(in: hosted)
        #expect(VoiceViewSupport.leaf("Inspector.Button.ConfirmVoiceName", in: elements) == nil)
        #expect(!HostedAccessibility.words(in: hosted.host).joined().contains("Named by voice"))

        let header = turnHeader(model, label: "Speaker 2")
        defer { header.close() }
        let headerElement = try #require(VoiceViewSupport.leaf("Chunk.TurnHeader", in: VoiceViewSupport.elements(in: header)))
        #expect(!headerElement.actions.contains("Confirm"))
    }

    @Test("the turn header reads the mark with the name, lists Confirm and Not Them first, and answers from there")
    func turnHeaderAnswers() async throws {
        let (model, _) = try await VoiceViewSupport.namedByVoice("vrd-turn")
        let hosted = turnHeader(model, label: "Anna")
        defer { hosted.close() }
        let header = try #require(VoiceViewSupport.leaf("Chunk.TurnHeader", in: VoiceViewSupport.elements(in: hosted)))
        #expect(header.label?.hasPrefix("Anna, Named by voice") == true, "\(header.label ?? "")")
        #expect(Array(header.actions.prefix(2)) == ["Confirm", "Not Them"])

        #expect(HostedAccessibility.perform("Not Them", on: header))
        let restored = await waitUntil { model.transcript?.uniqueSpeakers.contains("Speaker 1") == true }
        #expect(restored)
    }

    @Test("the speaker popover shows the mark under the name with both answers")
    func popoverShowsTheMark() async throws {
        let (model, _) = try await VoiceViewSupport.namedByVoice("vrd-popover")
        let hosted = HostedWindow(AssignSpeakerPopover(label: "Anna") {}.environment(model), width: 280, height: 420)
        defer { hosted.close() }
        let elements = VoiceViewSupport.elements(in: hosted)
        #expect(VoiceViewSupport.leaf("Assign.Button.ConfirmVoiceName", in: elements) != nil)
        #expect(VoiceViewSupport.leaf("Assign.Button.NotThem", in: elements) != nil)
        let words = HostedAccessibility.words(in: hosted.host)
        #expect(words.contains("Anna, Named by voice"))
    }
}

@MainActor
@Suite("Voice Recognition settings", .serialized)
struct VoiceRecognitionSettingsTests {

    private func pane(_ model: AppModel) -> HostedWindow {
        HostedWindow(PeoplePane().environment(model), width: 760, height: 1600)
    }

    private static let switchLine =
        "When you name a speaker, Parola learns their voice and names them in later transcripts. Voices stay on this Mac."

    @Test("off, the section keeps the switch and its line, and Forget All Voices… only while voices are stored")
    func offKeepsTheSwitch() async throws {
        let model = PeopleTestSupport.makeModel("vrd-settings-off")
        #expect(!model.settings.voiceRecognitionEnabled)
        let empty = pane(model)
        let emptyElements = VoiceViewSupport.elements(in: empty)
        let toggle = try #require(VoiceViewSupport.leaf("People.Toggle.VoiceRecognition", in: emptyElements))
        #expect(toggle.name == "Recognize people by voice")
        #expect(HostedAccessibility.words(in: empty.host).contains(Self.switchLine))
        #expect(VoiceViewSupport.leaf("People.Button.LearnVoices", in: emptyElements) == nil)
        #expect(VoiceViewSupport.leaf("People.Button.ForgetAllVoices", in: emptyElements) == nil)
        empty.close()

        _ = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        let stored = pane(model)
        defer { stored.close() }
        let storedElements = VoiceViewSupport.elements(in: stored)
        #expect(VoiceViewSupport.leaf("People.Button.ForgetAllVoices", in: storedElements) != nil)
        #expect(VoiceViewSupport.leaf("People.Button.LearnVoices", in: storedElements) == nil)
    }

    @Test("on, Learn Voices shows its progress, stops on Stop, and ends saying how many voices it learned")
    func learnVoices() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("vrd-settings-learn")
        fake.hear("Anna", as: VoiceTestSupport.voice(1))
        let anna = try await VoiceTestSupport.person(model, "Anna")
        model.settings.voiceRecognitionEnabled = false
        for _ in 0..<2 {
            let entry = try await VoiceTestSupport.seed(model, transcript: VoiceTestSupport.transcript(["Anna"]))
            try await VoiceTestSupport.open(model, entry)
            await model.peopleController.assignSpeaker(label: "Anna", to: anna)
        }
        await model.awaitVoiceWork()
        model.settings.voiceRecognitionEnabled = true
        fake.hold()
        let hosted = pane(model)
        defer { hosted.close() }
        let idle = VoiceViewSupport.elements(in: hosted)
        #expect(VoiceViewSupport.leaf("People.Button.LearnVoices", in: idle)?.name == "Learn Voices from My Transcripts")

        #expect(HostedAccessibility.press(endingWith: "People.Button.LearnVoices", in: hosted.host))
        let started = await waitUntil { fake.calls.count == 1 }
        #expect(started)
        let running = VoiceViewSupport.elements(in: hosted)
        #expect(HostedAccessibility.words(in: hosted.host).contains("Transcript 1 of 2"))
        #expect(VoiceViewSupport.leaf("People.Button.LearnVoices", in: running) == nil)
        #expect(HostedAccessibility.press(endingWith: "People.Button.StopLearningVoices", in: hosted.host))
        fake.release()
        await model.awaitVoiceLearning()
        #expect(model.voiceLearning == .idle)

        _ = VoiceViewSupport.elements(in: hosted)
        #expect(HostedAccessibility.press(endingWith: "People.Button.LearnVoices", in: hosted.host))
        await model.awaitVoiceLearning()
        #expect(model.voiceLearning == .finished(learned: 2))
        _ = VoiceViewSupport.elements(in: hosted)
        #expect(HostedAccessibility.words(in: hosted.host).contains("Parola learned the voices of 2 speakers."))
    }

    @Test("a voice model that can't be downloaded is said in one line, and Learn Voices stays to try again")
    func modelUnavailable() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("vrd-settings-model")
        fake.removeModel(refusingDownload: true)
        model.learnVoicesFromLibrary()
        await model.awaitVoiceLearning()
        #expect(model.voiceLearning == .modelUnavailable)

        let hosted = pane(model)
        defer { hosted.close() }
        let elements = VoiceViewSupport.elements(in: hosted)
        let line = String(localized: "Parola couldn't download the voice model. Check your connection and the free space for models, then try again.")
        #expect(HostedAccessibility.words(in: hosted.host).contains(line))
        #expect(VoiceViewSupport.leaf("People.Button.LearnVoices", in: elements) != nil)
    }

    @Test("a voices file that can't be read is said in one line")
    func storeProblem() async throws {
        let library = makeTempLibraryURL("vrd-settings-problem")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: library.appending(path: SpeakerVoiceStore.voicesFileName))
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: library)
        let reported = await waitUntil { model.voiceStoreProblem != nil }
        #expect(reported)

        let hosted = pane(model)
        defer { hosted.close() }
        _ = VoiceViewSupport.elements(in: hosted)
        let line = String(localized: "Parola couldn't read the voices file, so the voices in it aren't used.")
        #expect(HostedAccessibility.words(in: hosted.host).contains(line))
    }
}

@MainActor
@Suite("Voice per person", .serialized)
struct PersonVoiceViewTests {

    @Test("a person with a learned voice shows the voice glyph with its tooltip; a person without one shows none")
    func voiceGlyph() async throws {
        let (model, _) = VoiceTestSupport.makeModel("vrd-person-glyph")
        _ = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        _ = try await VoiceTestSupport.person(model, "Bruno")
        let hosted = HostedWindow(PeopleDirectoryList().environment(model), width: 480, height: 300)
        defer { hosted.close() }
        let elements = VoiceViewSupport.elements(in: hosted)
        #expect(VoiceViewSupport.leaf("People.Image.Voice.Anna", in: elements)?.name == "Parola knows this voice")
        #expect(VoiceViewSupport.leaf("People.Image.Voice.Bruno", in: elements) == nil)
    }

    private func menuItems(_ person: Person, _ model: AppModel) -> HostedWindow {
        HostedWindow(
            VStack(alignment: .leading) { PersonVoiceMenuItems(person: person) }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .environment(model),
            width: 300, height: 160
        )
    }

    @Test("Recognize by Voice is offered for a person with a voice or with recognition off, Forget This Voice only with a voice")
    func menuItemsFollowThePerson() async throws {
        let (model, _) = VoiceTestSupport.makeModel("vrd-person-items")
        let anna = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        let bruno = try await VoiceTestSupport.person(model, "Bruno")
        let carla = try await VoiceTestSupport.person(model, "Carla")
        await model.setVoiceRecognition(false, for: carla.id)
        var offered: [String: [String]] = [:]
        for person in [anna, bruno, carla] {
            let hosted = menuItems(person, model)
            var names: [String] = []
            for identifier in VoiceViewSupport.elements(in: hosted).compactMap(\.identifier) where identifier.hasSuffix(".\(person.name)") {
                if let name = identifier.split(separator: ".").dropLast().last.map(String.init), !names.contains(name) {
                    names.append(name)
                }
            }
            offered[person.name] = names
            hosted.close()
        }
        #expect(offered["Anna"] == ["RecognizeByVoice", "ForgetVoice"])
        #expect(offered["Bruno"] == [])
        #expect(offered["Carla"] == ["RecognizeByVoice"])
    }

    @Test("turning Recognize by Voice off drops the voice and keeps the person from being learned; Forget This Voice keeps recognition on")
    func menuItemsAnswer() async throws {
        let (model, _) = VoiceTestSupport.makeModel("vrd-person-answer")
        let anna = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        let bruno = try await VoiceTestSupport.person(model, "Bruno", voice: 2)

        let annaItems = menuItems(anna, model)
        defer { annaItems.close() }
        _ = VoiceViewSupport.elements(in: annaItems)
        #expect(HostedAccessibility.press(endingWith: "People.MenuItem.RecognizeByVoice.Anna", in: annaItems.host))
        let annaOff = await waitUntil { model.peopleNotRecognized.contains(anna.id) }
        #expect(annaOff)
        #expect(!model.peopleWithVoice.contains(anna.id))

        let brunoItems = menuItems(bruno, model)
        defer { brunoItems.close() }
        _ = VoiceViewSupport.elements(in: brunoItems)
        #expect(HostedAccessibility.press(endingWith: "People.MenuItem.ForgetVoice.Bruno", in: brunoItems.host))
        let brunoForgotten = await waitUntil { !model.peopleWithVoice.contains(bruno.id) }
        #expect(brunoForgotten)
        #expect(!model.peopleNotRecognized.contains(bruno.id))
    }

    @Test("forgetting one person's voice leaves the others and lets that person be learned again")
    func forgetOneVoice() async throws {
        let (model, _) = VoiceTestSupport.makeModel("vrd-person-forget")
        let anna = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        let bruno = try await VoiceTestSupport.person(model, "Bruno", voice: 2)

        await model.forgetVoice(of: anna.id)

        #expect(model.peopleWithVoice == [bruno.id])
        #expect(model.peopleNotRecognized.isEmpty)
        let sample = VoiceSample(embedding: VoiceTestSupport.voice(1), seconds: 30, entryID: "again", speaker: "Anna", source: .file)
        #expect(await model.withVoiceStore { await $0.add(sample, for: anna.id) })
    }
}
