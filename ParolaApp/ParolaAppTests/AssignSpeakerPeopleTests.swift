import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// Seeds a library entry with two speakers, opens it, and waits for the model to settle on it.
@MainActor
enum PeopleTestSupport {
    static func makeModel(_ label: String, standIns: PeopleController.StandIns? = nil) -> AppModel {
        AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(label), peopleStandIns: standIns)
    }

    static func transcript(text: String = "hello") -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(
                    id: 0, start: 0, end: 1, text: text, speaker: "SPEAKER_00",
                    words: [WordTiming(id: "0-0", word: text, start: 0, end: 1, probability: 1, speaker: "SPEAKER_00")]
                ),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "there", speaker: "SPEAKER_01"),
                TranscriptSegment(id: 2, start: 2, end: 3, text: "again", speaker: "SPEAKER_00"),
            ],
            language: "en",
            modelName: "stub"
        )
    }

    static func seed(_ model: AppModel, text: String = "hello") async throws -> LibraryEntry {
        // A no-Spotlight store on the model's library dir: the real indexer can hang in the test host.
        let store = LibraryStore(libraryURL: model.library.libraryURL, extraIndexer: nil)
        let entry = try await store.add(transcript: transcript(text: text), audioSource: nil, category: .transcription)
        // The model's store cached its list at init, so another store's write only shows once that cache goes.
        await model.library.dropCaches()
        await model.refreshLibraryAndWait()
        return entry
    }

    static func open(_ model: AppModel, entry: LibraryEntry) async throws {
        try await awaitGuarded("opening \(entry.id)") { try await model.openEntry(entry.id) }
        // The open ends with a library refresh; letting it land keeps its snapshot from overwriting the map a later assignment patches in.
        await awaitGuarded("the open's library refresh") { await model.libraryRefreshTask?.value }
    }

    static func openSeededEntry(_ model: AppModel) async throws -> LibraryEntry {
        let entry = try await seed(model)
        try await open(model, entry: entry)
        return entry
    }
}

@MainActor
@Suite("Assigning speakers to people")
struct AssignSpeakerPeopleTests {

    @Test("assigning a new name renames every segment with that label and records the map")
    func assignNewPerson() async throws {
        let model = PeopleTestSupport.makeModel("assignpeople")
        let entry = try await PeopleTestSupport.openSeededEntry(model)

        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")

        #expect(model.transcript?.segments.map(\.speaker) == ["Ada", "SPEAKER_01", "Ada"])
        #expect(model.transcript?.segments.first?.words?.map(\.speaker) == ["Ada"])
        let person = try #require(model.peopleController.person(forSpeaker: "Ada"))
        #expect(person.usageCount == 1)
        #expect(model.peopleController.speakerAssignments == ["Ada": person.id])
        #expect(model.libraryEntry(id: entry.id)?.personIDs == [person.id])
    }

    @Test("typing an existing name in another casing keeps the stored spelling in the segment and the directory")
    func existingPersonKeepsSpelling() async throws {
        let model = PeopleTestSupport.makeModel("assigncasing")
        _ = try await PeopleTestSupport.openSeededEntry(model)
        await model.peopleController.addPerson(named: "Alice")

        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "alice")
        await model.peopleController.assignSegment(1, toNewPersonNamed: "ALICE")
        await model.peopleController.addPerson(named: "alice")

        #expect(model.transcript?.segments.map(\.speaker) == ["Alice", "Alice", "Alice"])
        #expect(model.peopleController.people.map(\.name) == ["Alice"])
        #expect(model.peopleController.people.first?.usageCount == 3)
    }

    @Test("the map reaches the bundle on disk")
    func mapIsPersisted() async throws {
        let model = PeopleTestSupport.makeModel("assignpersist")
        let entry = try await PeopleTestSupport.openSeededEntry(model)

        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")
        let assigned = try #require(model.peopleController.speakerAssignments["Ada"])

        let stored = try await model.library.load(entry.id).entry.speakerAssignments
        #expect(stored == ["Ada": assigned])
    }

    @Test("assigning an existing person counts the use and re-keys the map")
    func assignExistingPerson() async throws {
        let model = PeopleTestSupport.makeModel("assignexisting")
        _ = try await PeopleTestSupport.openSeededEntry(model)

        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")
        let ada = try #require(model.peopleController.person(forSpeaker: "Ada"))

        await model.peopleController.assignSpeaker(label: "SPEAKER_01", to: ada)

        #expect(model.peopleController.people.first?.usageCount == 2)
        #expect(model.transcript?.segments.map(\.speaker) == ["Ada", "Ada", "Ada"])
        #expect(model.peopleController.speakerAssignments == ["Ada": ada.id])
    }

    @Test("the assignment is one undo step, and undo puts the labels back")
    func assignmentUndoes() async throws {
        let model = PeopleTestSupport.makeModel("assignundo")
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        _ = try await PeopleTestSupport.openSeededEntry(model)

        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")
        #expect(undo.undoActionName == "Assign Speaker")

        undo.undo()
        #expect(model.transcript?.segments.map(\.speaker) == ["SPEAKER_00", "SPEAKER_01", "SPEAKER_00"])
    }

    @Test("clearing a speaker drops the label from the segments and the map")
    func clearSpeaker() async throws {
        let model = PeopleTestSupport.makeModel("assignclear")
        _ = try await PeopleTestSupport.openSeededEntry(model)

        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")

        await model.peopleController.clearSpeaker(label: "Ada")

        #expect(model.transcript?.segments.map(\.speaker) == [nil, "SPEAKER_01", nil])
        #expect(model.transcript?.segments.first?.words?.map(\.speaker) == [nil])
        #expect(model.peopleController.speakerAssignments.isEmpty)
    }

    @Test("unassigning keeps the label on its segments and drops the person, as one undo step")
    func unassignKeepsTheLabel() async throws {
        let model = PeopleTestSupport.makeModel("assignunassign")
        let entry = try await PeopleTestSupport.openSeededEntry(model)
        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")
        let ada = try #require(model.peopleController.person(forSpeaker: "Ada"))
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo

        await model.peopleController.unassignSpeaker(label: "Ada")

        #expect(model.transcript?.segments.map(\.speaker) == ["Ada", "SPEAKER_01", "Ada"])
        #expect(model.peopleController.speakerAssignments.isEmpty)
        #expect(model.peopleController.person(forSpeaker: "Ada") == nil)
        #expect(try await model.library.load(entry.id).entry.speakerAssignments.isEmpty)
        #expect(undo.undoActionName == "Unassign Speaker")

        undo.undo()
        #expect(model.peopleController.speakerAssignments == ["Ada": ada.id])
        undo.redo()
        #expect(model.peopleController.speakerAssignments.isEmpty)
    }

    @Test("an assignment outside the library rewrites the transcript and records nothing")
    func assignWithoutAnEntry() async throws {
        let model = PeopleTestSupport.makeModel("assignnoentry")
        model.transcript = PeopleTestSupport.transcript()

        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")

        #expect(model.transcript?.segments.first?.speaker == "Ada")
        #expect(model.peopleController.speakerAssignments.isEmpty)
        #expect(model.peopleController.people.map(\.name) == ["Ada"])
    }

    @Test("an assigned label wears the person's colour, an unassigned one its own")
    func chipColours() async throws {
        let model = PeopleTestSupport.makeModel("assigncolour")
        _ = try await PeopleTestSupport.openSeededEntry(model)

        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")
        let ada = try #require(model.peopleController.person(forSpeaker: "Ada"))

        #expect(DS.speakerColor(for: "Ada", colorIndex: ada.colorIndex) == DS.speakerPalette[ada.colorIndex])
        #expect(DS.speakerPalette.contains(DS.speakerColor(for: "SPEAKER_01", colorIndex: nil)))
    }

    /// SpeakerFilterRow, SegmentCard and the inspector's People rows all wear `model.peopleController.speakerColor(for:)`, so this checks that one function rather than retyping its expression.
    @Test("an assigned speaker's colour is the palette entry their person owns")
    func assignedSpeakerColorsAgreeAcrossSurfaces() async throws {
        let model = PeopleTestSupport.makeModel("assignspeakerchips")
        _ = try await PeopleTestSupport.openSeededEntry(model)

        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")
        await model.peopleController.assignSpeaker(label: "SPEAKER_01", toNewPersonNamed: "Grace")
        let ada = try #require(model.peopleController.person(forSpeaker: "Ada"))
        let grace = try #require(model.peopleController.person(forSpeaker: "Grace"))
        #expect(ada.colorIndex != grace.colorIndex)

        #expect(model.peopleController.speakerColor(for: "Ada") == DS.speakerPalette[ada.colorIndex])
        #expect(model.peopleController.speakerColor(for: "Grace") == DS.speakerPalette[grace.colorIndex])
    }

    @Test("no transcript surface colours a speaker by its label alone")
    func transcriptSurfacesColourByPerson() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ParolaApp/Views/Transcript")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(files.count > 10)
        let labelOnly = try Regex(#"DS\.speakerColor\(for: [^,()]+\)"#)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let hits = text.matches(of: labelOnly).count
            #expect(hits == 0, "\(file.lastPathComponent) uses the label hash; use model.peopleController.speakerColor(for:)")
        }
    }

    @Test("the palette has a colour for every index the store hands out")
    func paletteCoversTheStore() {
        #expect(DS.speakerPalette.count == PeopleStore.colorCount)
    }

    @Test("renaming the label keeps the assignment, its colour and the filter")
    func renamingTheLabelKeepsTheAssignment() async throws {
        let model = PeopleTestSupport.makeModel("assignrenamelabel")
        let entry = try await PeopleTestSupport.openSeededEntry(model)
        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")
        let ada = try #require(model.peopleController.person(forSpeaker: "Ada"))

        model.peopleController.renameSpeakerLabel("Ada", to: "Ada L.")
        await model.peopleController.awaitSpeakerAssignmentWrites()

        #expect(model.transcript?.segments.map(\.speaker) == ["Ada L.", "SPEAKER_01", "Ada L."])
        #expect(model.peopleController.speakerAssignments == ["Ada L.": ada.id])
        #expect(model.peopleController.person(forSpeaker: "Ada L.")?.id == ada.id)
        #expect(SpeakerRowState.of(person: model.peopleController.person(forSpeaker: "Ada L."), label: "Ada L.") == .person("Ada"))
        #expect(model.peopleController.speakerColorIndices["Ada L."] == ada.colorIndex)
        #expect(model.peopleController.entries(withPerson: ada.id).map(\.id) == [entry.id])
        // The rename carried the person over instead of minting one under the new text.
        #expect(model.peopleController.people.map(\.name) == ["Ada"])
        #expect(try await model.library.load(entry.id).entry.speakerAssignments == ["Ada L.": ada.id])
    }

    @Test("renaming a label nobody stands for to a fresh name mints nobody")
    func renamingAnUnassignedLabelMintsNobody() async throws {
        let model = PeopleTestSupport.makeModel("assignrenamefresh")
        _ = try await PeopleTestSupport.openSeededEntry(model)

        model.peopleController.renameSpeakerLabel("SPEAKER_01", to: "Grace")
        await model.peopleController.awaitSpeakerAssignmentWrites()

        #expect(model.transcript?.segments.map(\.speaker) == ["SPEAKER_00", "Grace", "SPEAKER_00"])
        #expect(model.peopleController.people.isEmpty)
        #expect(model.peopleController.speakerAssignments.isEmpty)
    }

    @Test("renaming a label to someone the directory knows assigns them")
    func renamingAnUnassignedLabelToAKnownPersonAssigns() async throws {
        let model = PeopleTestSupport.makeModel("assignrenameknown")
        _ = try await PeopleTestSupport.openSeededEntry(model)
        await model.peopleController.addPerson(named: "Grace")
        let grace = try #require(model.peopleController.person(named: "Grace"))

        model.peopleController.renameSpeakerLabel("SPEAKER_01", to: "Grace")
        await pollUntil("the rename to count as a second use") { model.peopleController.people.first?.usageCount == 2 }

        #expect(model.transcript?.segments.map(\.speaker) == ["SPEAKER_00", "Grace", "SPEAKER_00"])
        #expect(model.peopleController.speakerAssignments == ["Grace": grace.id])
        #expect(model.peopleController.person(forSpeaker: "Grace")?.id == grace.id)
        #expect(model.peopleController.speakerColorIndices["Grace"] == grace.colorIndex)
        #expect(model.peopleController.people.map(\.name) == ["Grace"])
    }

    @Test("a name that only differs in case still lands on the same person")
    func renamingToADifferentSpellingAssignsTheSamePerson() async throws {
        let model = PeopleTestSupport.makeModel("assignrenamecase")
        _ = try await PeopleTestSupport.openSeededEntry(model)
        await model.peopleController.addPerson(named: "Grace Hopper")
        let grace = try #require(model.peopleController.person(named: "Grace Hopper"))

        model.peopleController.renameSpeakerLabel("SPEAKER_01", to: "grace hopper")
        await pollUntil("the rename to count as a second use") { model.peopleController.people.first?.usageCount == 2 }

        #expect(model.peopleController.speakerAssignments == ["grace hopper": grace.id])
        // Counting the use must not rewrite the person to the typed spelling.
        #expect(model.peopleController.people.map(\.name) == ["Grace Hopper"])
    }

    @Test("the Speakers sheet's renames come back on one undo")
    func bulkRenamesUndoTogether() async throws {
        let model = PeopleTestSupport.makeModel("assignbulkundo")
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        _ = try await PeopleTestSupport.openSeededEntry(model)
        await model.peopleController.addPerson(named: "Ada")
        await model.peopleController.addPerson(named: "Grace")
        let ada = try #require(model.peopleController.person(named: "Ada"))
        let grace = try #require(model.peopleController.person(named: "Grace"))

        model.peopleController.applySpeakerRenames(["SPEAKER_00": "Ada", "SPEAKER_01": "Grace"])
        await model.peopleController.awaitSpeakerAssignmentWrites()
        #expect(model.transcript?.segments.map(\.speaker) == ["Ada", "Grace", "Ada"])
        #expect(model.peopleController.speakerAssignments == ["Ada": ada.id, "Grace": grace.id])

        undo.undo()

        #expect(model.transcript?.segments.map(\.speaker) == ["SPEAKER_00", "SPEAKER_01", "SPEAKER_00"])
        #expect(model.peopleController.speakerAssignments.isEmpty)
    }

    @Test("a rename onto a label the same pass renames does not chain")
    func chainedRenamesDoNotCollapse() async throws {
        let model = PeopleTestSupport.makeModel("assignchainedrename")
        _ = try await PeopleTestSupport.openSeededEntry(model)

        model.peopleController.applySpeakerRenames(["SPEAKER_00": "SPEAKER_01", "SPEAKER_01": "Anna"])
        await model.peopleController.awaitSpeakerAssignmentWrites()

        #expect(model.transcript?.segments.map(\.speaker) == ["SPEAKER_01", "Anna", "SPEAKER_01"])
        #expect(model.transcript?.segments.first?.words?.first?.speaker == "SPEAKER_01")
    }

    @Test("undo puts the map back, and redo re-applies it")
    func assignmentMapRoundTripsThroughUndo() async throws {
        let model = PeopleTestSupport.makeModel("assignmapundo")
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        _ = try await PeopleTestSupport.openSeededEntry(model)

        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")
        let ada = try #require(model.peopleController.person(forSpeaker: "Ada"))
        #expect(model.peopleController.speakerAssignments == ["Ada": ada.id])

        undo.undo()
        #expect(model.transcript?.segments.first?.speaker == "SPEAKER_00")
        #expect(model.peopleController.speakerAssignments.isEmpty)

        undo.redo()
        #expect(model.transcript?.segments.first?.speaker == "Ada")
        #expect(model.peopleController.speakerAssignments == ["Ada": ada.id])
    }

    @Test("undo of a label rename re-keys the map back")
    func labelRenameMapRoundTripsThroughUndo() async throws {
        let model = PeopleTestSupport.makeModel("assignrenameundo")
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        _ = try await PeopleTestSupport.openSeededEntry(model)
        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")
        let ada = try #require(model.peopleController.person(forSpeaker: "Ada"))

        model.peopleController.renameSpeakerLabel("Ada", to: "Ada L.")
        await model.peopleController.awaitSpeakerAssignmentWrites()
        undo.undo()

        #expect(model.transcript?.segments.first?.speaker == "Ada")
        #expect(model.peopleController.speakerAssignments == ["Ada": ada.id])
    }

    @Test("two assignments in flight both land in the map")
    func concurrentAssignmentsBothLand() async throws {
        let model = PeopleTestSupport.makeModel("assignconcurrent")
        let entry = try await PeopleTestSupport.openSeededEntry(model)

        async let first: Void = model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")
        async let second: Void = model.peopleController.assignSpeaker(label: "SPEAKER_01", toNewPersonNamed: "Grace")
        _ = await (first, second)
        await model.peopleController.awaitSpeakerAssignmentWrites()

        #expect(Set(model.peopleController.speakerAssignments.keys) == ["Ada", "Grace"])
        let stored = try await model.library.load(entry.id).entry.speakerAssignments
        #expect(Set(stored.keys) == ["Ada", "Grace"])
    }

    @Test("re-picking the person already on a label counts no new use")
    func rePickingCountsNothing() async throws {
        let model = PeopleTestSupport.makeModel("assignrepick")
        _ = try await PeopleTestSupport.openSeededEntry(model)
        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")
        let ada = try #require(model.peopleController.person(forSpeaker: "Ada"))

        await model.peopleController.assignSpeaker(label: "Ada", to: ada)

        #expect(model.peopleController.people.first?.usageCount == 1)
    }

    @Test("picking a raw label for one segment mints nobody")
    func perSegmentRawLabelMintsNobody() async throws {
        let model = PeopleTestSupport.makeModel("assignrawlabel")
        _ = try await PeopleTestSupport.openSeededEntry(model)

        model.assignSpeaker("SPEAKER_01", toSegmentID: 0)
        // Let the store hop the per-segment path takes settle before reading the directory.
        await settle()

        #expect(model.transcript?.segments.map(\.speaker) == ["SPEAKER_01", "SPEAKER_01", "SPEAKER_00"])
        #expect(model.peopleController.people.isEmpty)
        #expect(model.peopleController.speakerAssignments.isEmpty)
    }

    @Test("naming a segment's speaker makes the person and records the map")
    func perSegmentNewPersonMints() async throws {
        let model = PeopleTestSupport.makeModel("assignsegmentnew")
        _ = try await PeopleTestSupport.openSeededEntry(model)

        await model.peopleController.assignSegment(1, toNewPersonNamed: "Grace")

        #expect(model.transcript?.segments.map(\.speaker) == ["SPEAKER_00", "Grace", "SPEAKER_00"])
        let grace = try #require(model.peopleController.person(forSpeaker: "Grace"))
        #expect(grace.usageCount == 1)
        #expect(model.peopleController.speakerAssignments == ["Grace": grace.id])
    }

    @Test("a per-segment pick of a name the directory knows records the map")
    func perSegmentKnownPersonRecordsTheMap() async throws {
        let model = PeopleTestSupport.makeModel("assignknownperson")
        _ = try await PeopleTestSupport.openSeededEntry(model)
        await model.peopleController.addPerson(named: "Grace")

        model.assignSpeaker("Grace", toSegmentID: 1)
        await pollUntil("the pick to count as a second use") { model.peopleController.person(forSpeaker: "Grace")?.usageCount == 2 }

        let grace = try #require(model.peopleController.person(forSpeaker: "Grace"))
        #expect(grace.usageCount == 2)
        #expect(model.peopleController.people.map(\.name) == ["Grace"])
    }

    @Test("undoing a per-segment new person takes its assignment back and keeps the person")
    func perSegmentNewPersonUndoes() async throws {
        let model = PeopleTestSupport.makeModel("assignsegmentundo")
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        _ = try await PeopleTestSupport.openSeededEntry(model)

        await model.peopleController.assignSegment(1, toNewPersonNamed: "Grace")
        let grace = try #require(model.peopleController.person(forSpeaker: "Grace"))
        #expect(model.peopleController.usageCount(of: grace) == 1)

        undo.undo()
        #expect(model.transcript?.segments.map(\.speaker) == ["SPEAKER_00", "SPEAKER_01", "SPEAKER_00"])
        #expect(model.peopleController.speakerAssignments.isEmpty)
        #expect(model.peopleController.usageCount(of: grace) == 0)
        #expect(model.peopleController.people.map(\.name) == ["Grace"])

        undo.redo()
        #expect(model.peopleController.speakerAssignments == ["Grace": grace.id])
        #expect(model.peopleController.usageCount(of: grace) == 1)
    }

    @Test("undoing a per-segment pick of a known person takes its assignment back")
    func perSegmentKnownPersonUndoes() async throws {
        let model = PeopleTestSupport.makeModel("assignknownundo")
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        _ = try await PeopleTestSupport.openSeededEntry(model)
        await model.peopleController.addPerson(named: "Grace")
        let grace = try #require(model.peopleController.person(named: "Grace"))

        model.assignSpeaker("Grace", toSegmentID: 1)
        #expect(model.peopleController.speakerAssignments == ["Grace": grace.id])

        undo.undo()
        #expect(model.peopleController.speakerAssignments.isEmpty)
        #expect(model.peopleController.usageCount(of: grace) == 0)
    }

    @Test("a person's count is the labels standing for them, so undoing an assignment lowers it")
    func usageCountFollowsTheMaps() async throws {
        let model = PeopleTestSupport.makeModel("assigncountundo")
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        _ = try await PeopleTestSupport.openSeededEntry(model)
        await model.peopleController.addPerson(named: "Ada")
        let ada = try #require(model.peopleController.person(named: "Ada"))
        #expect(model.peopleController.usageCount(of: ada) == 0)

        await model.peopleController.assignSpeaker(label: "SPEAKER_00", to: ada)
        #expect(model.peopleController.usageCount(of: ada) == 1)

        undo.undo()
        #expect(model.peopleController.speakerAssignments.isEmpty)
        #expect(model.peopleController.usageCount(of: ada) == 0)
    }

    @Test("the row names the person only when the label differs")
    func pillStates() {
        let ada = Person(name: "Ada")
        #expect(SpeakerRowState.of(person: nil, label: "SPEAKER_00") == .unassigned)
        #expect(SpeakerRowState.of(person: ada, label: "Ada") == .assigned)
        #expect(SpeakerRowState.of(person: ada, label: "SPEAKER_00") == .person("Ada"))
    }

    @Test("the inspector counts the segments behind each speaker")
    func speakerSegmentCounts() async throws {
        let model = PeopleTestSupport.makeModel("assigncounts")
        _ = try await PeopleTestSupport.openSeededEntry(model)

        let rows = model.peopleController.speakerSegmentCounts
        #expect(rows.map(\.label) == ["SPEAKER_00", "SPEAKER_01"])
        #expect(rows.map(\.count) == [2, 1])
    }

    @Test("a segment's speaker menu lists this transcript's speakers, then people who aren't one of them")
    func segmentMenuListsSpeakersThenPeople() async throws {
        let model = PeopleTestSupport.makeModel("segmentchoices")
        _ = try await PeopleTestSupport.openSeededEntry(model)
        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")
        await model.peopleController.addPerson(named: "Grace")

        let choices = model.peopleController.segmentSpeakerChoices(peopleLimit: 10)

        #expect(Set(choices.speakers) == ["Ada", "SPEAKER_01"])
        #expect(choices.people.top.map(\.name) == ["Grace"])
        #expect(choices.people.more.isEmpty)
    }

    @Test("a people menu shows the first ten by use and keeps everyone else one level down, by name")
    func peopleMenusReachEveryone() async {
        let model = PeopleTestSupport.makeModel("peoplemore")
        let names = ["Zoe", "Ada", "Mia", "Bea", "Kim", "Lou", "Max", "Ned", "Oli", "Pat", "Ray", "Sam"]
        for name in names { await model.peopleController.addPerson(named: name) }

        let choices = model.peopleController.personMenuChoices(limit: 10)

        #expect(choices.top.map(\.name) == model.peopleController.peopleByUse.prefix(10).map(\.name))
        let more = choices.more.map(\.name)
        #expect(more.count == 2)
        #expect(more == more.sorted())
        #expect(Set(choices.top.map(\.name) + more) == Set(names))
    }

    private func passNamingStefano() -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "Welcome", speaker: "Guest"),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "Thanks", speaker: "Stefano"),
            ],
            language: "en", modelName: "stub"
        )
    }

    @Test("a full pass that replaces the live transcript gives your side to the person marked as you")
    func livePassAssignsMe() async throws {
        let model = PeopleTestSupport.makeModel("livepassme")
        await model.peopleController.addPerson(named: "Stefano")
        let me = try #require(model.peopleController.person(named: "Stefano"))
        await model.peopleController.setMePerson(me.id)
        let entry = try await PeopleTestSupport.seed(model)
        let snapshot = try await model.library.edits(of: entry.id)

        _ = try await model.land(.livePass(of: entry.id, transcript: passNamingStefano(), expecting: snapshot)).value
        await model.awaitLandingSteps()

        #expect(try await model.library.load(entry.id).entry.speakerAssignments == ["Stefano": me.id])
    }

    @Test("a full pass dropped because the entry was edited leaves its speaker map as the edit left it")
    func refusedLivePassAssignsNobody() async throws {
        let model = PeopleTestSupport.makeModel("livepassrefusedme")
        await model.peopleController.addPerson(named: "Stefano")
        await model.peopleController.addPerson(named: "Ada")
        let me = try #require(model.peopleController.person(named: "Stefano"))
        let ada = try #require(model.peopleController.person(named: "Ada"))
        await model.peopleController.setMePerson(me.id)
        let entry = try await PeopleTestSupport.seed(model)
        let snapshot = try await model.library.edits(of: entry.id)
        try await model.library.mutateSpeakerAssignments(for: entry.id) { $0["SPEAKER_00"] = ada.id }

        await #expect(throws: LivePassEditedEntry.self) {
            _ = try await model.land(.livePass(of: entry.id, transcript: passNamingStefano(), expecting: snapshot)).value
        }
        await model.awaitLandingSteps()

        let stored = try await model.library.load(entry.id)
        #expect(stored.entry.speakerAssignments == ["SPEAKER_00": ada.id])
        #expect(stored.document.transcript.segments.map(\.speaker) == ["SPEAKER_00", "SPEAKER_01", "SPEAKER_00"])
    }
}
