import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("People on their own")
struct PeopleControllerTests {

    @MainActor
    final class FakeHost: PeopleHost {
        var selectedEntryID: LibraryEntry.ID?
        var selectedEntrySpeakerAssignments: [String: UUID] = [:]
        var libraryEntries: [LibraryEntry] = []
        var personFilter: UUID?
        var transcript: Transcript?
        var smartChapters: [Chapter] = []
        var exportNotice: ExportNotice?
        private(set) var undoSteps: [String] = []
        private(set) var mapsChanged: [LibraryEntry.ID] = []

        func patchLibraryEntry(id: LibraryEntry.ID, _ edit: (inout ParolaDocument.Manifest) -> Void) {
            guard let index = libraryEntries.firstIndex(where: { $0.id == id }) else { return }
            var manifest = libraryEntries[index].manifest
            edit(&manifest)
            libraryEntries[index] = LibraryEntry(id: id, bundleURL: libraryEntries[index].bundleURL, manifest: manifest)
        }

        func applyTranscriptEdit(
            _ new: Transcript,
            actionName: String,
            textChanged: Bool,
            favorites: (old: Set<Int>, new: Set<Int>)?,
            notes: (old: [Int: String], new: [Int: String])?,
            assignments: SpeakerAssignmentEdit?,
            undoable: Bool
        ) {
            transcript = new
            if undoable { undoSteps.append(actionName) }
        }

        private(set) var segmentSpeakers: [String?] = []

        func applySegmentSpeaker(_ name: String?, toSegmentIDs ids: Set<TranscriptSegment.ID>, recording person: Person?) -> String? {
            segmentSpeakers.append(name)
            return nil
        }

        func registerUndoStep(actionName: String, target: AnyObject?, _ revert: @escaping @MainActor @Sendable (AppModel) -> Void) {
            undoSteps.append(actionName)
        }

        func withVoiceStore<T: Sendable>(_ work: @escaping @Sendable (SpeakerVoiceStore) async -> T) async -> T {
            await work(SpeakerVoiceStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("parola-voices-\(UUID().uuidString)")))
        }

        func refreshVoiceMirrors() async {}
        func voiceMapChanged(_ entryID: LibraryEntry.ID) { mapsChanged.append(entryID) }
        func voicePeopleMerged(_ source: UUID, into target: UUID) {}
        func voicePersonDeleted(_ person: UUID) {}
    }

    private static func transcript(_ speakers: [String]) -> Transcript {
        Transcript(
            segments: speakers.enumerated().map { index, speaker in
                TranscriptSegment(id: index, start: Double(index * 10), end: Double(index * 10 + 9), text: "line \(index)", speaker: speaker)
            },
            language: "en",
            modelName: "stub"
        )
    }

    private func makeController(
        _ label: String, playback: TranscriptPlayback = TranscriptPlayback(), standIns: PeopleController.StandIns = .init()
    ) -> (PeopleController, LibraryStore) {
        let folder = makeTempLibraryURL("people-\(label)")
        let library = LibraryStore(libraryURL: folder, mirrorsToSpotlight: false)
        let controller = PeopleController(
            peopleStore: PeopleStore(storageURL: folder.appendingPathComponent("People.json")),
            library: library, filePicker: TestFilePicker(), playback: playback,
            nameSuggester: SpeakerNameSuggester(library: library, settings: UserSettings(defaults: temporaryDefaults()), clock: ContinuousClock()),
            standIns: standIns
        )
        return (controller, library)
    }

    /// What a test does while a new person is being recorded for a name.
    @MainActor
    final class Meanwhile {
        var change: () -> Void = {}
    }

    private static func rerun(_ speakers: [String]) -> Transcript {
        Transcript(
            segments: speakers.enumerated().map { index, speaker in
                TranscriptSegment(id: index, start: Double(index * 10), end: Double(index * 10 + 9), text: "again \(index)", speaker: speaker)
            },
            language: "en",
            modelName: "stub"
        )
    }

    @Test("a new name for a label is written only if the same entry and the same lines are open once the person is recorded")
    func newNameForALabelWaitsForItsLines() async throws {
        let speakers = ["Speaker 1", "Speaker 2", "Speaker 1"]
        let changes: [(String, @MainActor (FakeHost) -> Void)] = [
            ("nothing", { _ in }),
            ("another entry", { host in
                host.selectedEntryID = "other"
                host.transcript = Self.transcript(speakers)
            }),
            ("a transcript run again", { host in host.transcript = Self.rerun(speakers) }),
        ]
        for (name, change) in changes {
            let meanwhile = Meanwhile()
            let (controller, _) = makeController("newname-\(name)", standIns: .init(newPersonRecordedHook: { meanwhile.change() }))
            let host = FakeHost()
            controller.connect(to: host)
            host.selectedEntryID = "open"
            host.transcript = Self.transcript(speakers)
            meanwhile.change = { change(host) }

            await controller.assignSpeaker(label: "Speaker 2", toNewPersonNamed: "Bea")

            let written = host.transcript?.segments.contains { $0.speaker == "Bea" } ?? false
            #expect(written == (name == "nothing"), "\(name)")
            #expect(controller.person(named: "Bea") != nil, "\(name)")
            withExtendedLifetime(host) {}
        }
    }

    @Test("a new name for one line is written only if the same entry and the same line are open once the person is recorded")
    func newNameForALineWaitsForIt() async throws {
        let speakers = ["Speaker 1", "Speaker 2"]
        let changes: [(String, @MainActor (FakeHost) -> Void)] = [
            ("nothing", { _ in }),
            ("another entry", { host in host.selectedEntryID = "other" }),
            ("a transcript run again", { host in host.transcript = Self.rerun(speakers) }),
        ]
        for (name, change) in changes {
            let meanwhile = Meanwhile()
            let (controller, _) = makeController("newline-\(name)", standIns: .init(newPersonRecordedHook: { meanwhile.change() }))
            let host = FakeHost()
            controller.connect(to: host)
            host.selectedEntryID = "open"
            host.transcript = Self.transcript(speakers)
            meanwhile.change = { change(host) }

            await controller.assignSegment(1, toNewPersonNamed: "Bea")

            #expect(host.segmentSpeakers == (name == "nothing" ? ["Bea"] : []), "\(name)")
            withExtendedLifetime(host) {}
        }
    }

    @Test("a rename reaches every entry that names the person, as one undo step on its host")
    func renameReachesTheLibrary() async throws {
        let (controller, library) = makeController("rename")
        let host = FakeHost()
        controller.connect(to: host)
        await controller.addPerson(named: "Ada")
        let ada = try #require(controller.person(named: "Ada"))
        let added = try await library.add(transcript: Self.transcript(["Ada", "Speaker 2"]), audioSource: nil, source: .file)
        _ = try await library.mutateSpeakerAssignments(for: added.id) { $0 = ["Ada": ada.id] }
        host.libraryEntries = [try await library.load(added.id).entry]

        await controller.renamePerson(ada.id, to: "Ada Lovelace")
        let stored = try await library.load(added.id)

        #expect(controller.people.map(\.name) == ["Ada Lovelace"])
        #expect(stored.document.transcript.segments.map(\.speaker) == ["Ada Lovelace", "Speaker 2"])
        #expect(stored.entry.speakerAssignments == ["Ada Lovelace": ada.id])
        #expect(host.libraryEntries.first?.speakerAssignments == ["Ada Lovelace": ada.id])
        #expect(host.undoSteps == ["Rename Person"])
        #expect(host.mapsChanged == [added.id])
        withExtendedLifetime(host) {}
    }

    @Test("the library's speaker maps give each person a count and their place in every list")
    func countsComeFromTheLibrary() async throws {
        let (controller, library) = makeController("counts")
        await controller.addPerson(named: "Ada")
        await controller.addPerson(named: "Bruno")
        let ada = try #require(controller.person(named: "Ada"))
        let bruno = try #require(controller.person(named: "Bruno"))
        var entries: [LibraryEntry] = []
        for map in [["Speaker 1": ada.id], ["Speaker 1": ada.id, "Speaker 2": bruno.id]] {
            let added = try await library.add(transcript: Self.transcript(["Speaker 1", "Speaker 2"]), audioSource: nil, source: .file)
            _ = try await library.mutateSpeakerAssignments(for: added.id) { $0 = map }
            entries.append(try await library.load(added.id).entry)
        }

        controller.libraryEntriesChanged(entries)

        #expect(controller.usageCount(of: ada) == 2)
        #expect(controller.usageCount(of: bruno) == 1)
        #expect(controller.transcriptCount(of: ada) == 2)
        #expect(controller.transcriptCount(of: bruno) == 1)
        #expect(controller.peopleByUse.map(\.name) == ["Ada", "Bruno"])
        #expect(controller.mostUsedPeople(limit: 1).map(\.name) == ["Ada"])
    }

    @Test("the unnamed-speaker jump moves the player it was given, and tells its host once every speaker has a name")
    func jumpMovesThePlayer() async throws {
        let playback = TranscriptPlayback()
        let (controller, _) = makeController("jump", playback: playback)
        let host = FakeHost()
        controller.connect(to: host)
        host.transcript = Self.transcript(["Anna", "Speaker 1", "Speaker 2"])

        controller.jumpToNextUnnamedSpeaker()
        #expect(playback.currentSegmentID == 1)
        #expect(playback.pendingRevealSegmentID == 1)
        #expect(host.exportNotice == nil)

        await controller.addPerson(named: "Bruno")
        let bruno = try #require(controller.person(named: "Bruno"))
        host.selectedEntrySpeakerAssignments = ["Speaker 1": bruno.id, "Speaker 2": bruno.id]
        controller.jumpToNextUnnamedSpeaker()

        #expect(playback.currentSegmentID == 1)
        #expect(host.exportNotice?.message == "Every speaker has a name.")
        withExtendedLifetime(host) {}
    }

    @Test("once its host is gone, the directory still answers and no speaker map reaches the library")
    func goneHostWritesNothing() async throws {
        let (controller, library) = makeController("gone")
        let entry = try await library.add(transcript: Self.transcript(["Speaker 1", "Speaker 2"]), audioSource: nil, source: .file)
        var host: FakeHost? = FakeHost()
        controller.connect(to: try #require(host))
        host?.libraryEntries = [entry]
        await controller.addPerson(named: "Ada")
        let ada = try #require(controller.person(named: "Ada"))
        controller.assignSpeakers(SpeakerAssignmentEdit(assign: ["Speaker 1": ada.id]), in: entry.id)
        await controller.awaitSpeakerAssignmentWrites()
        withExtendedLifetime(host) {}
        weak let goneHost = host
        host = nil

        controller.assignSpeakers(SpeakerAssignmentEdit(assign: ["Speaker 2": ada.id]), in: entry.id)
        await controller.awaitSpeakerAssignmentWrites()
        await controller.addPerson(named: "Bruno")

        #expect(goneHost == nil)
        #expect(try await library.load(entry.id).entry.speakerAssignments == ["Speaker 1": ada.id])
        #expect(controller.entries(withPerson: ada.id).isEmpty)
        #expect(controller.speakerAssignments.isEmpty)
        #expect(controller.people.map(\.name).sorted() == ["Ada", "Bruno"])
    }
}
