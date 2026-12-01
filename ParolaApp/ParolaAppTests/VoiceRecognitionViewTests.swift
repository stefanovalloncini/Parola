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
        #expect(model.speakerAssignments == ["Anna": anna.id])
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
        #expect(model.speakerAssignments.isEmpty)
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
