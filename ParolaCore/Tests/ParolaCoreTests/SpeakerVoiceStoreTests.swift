import Foundation
import Testing
@testable import ParolaCore

@Suite("Speaker voice store")
struct SpeakerVoiceStoreTests {
    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-voice-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func embedding(_ seed: Float) -> [Float] {
        (0..<VoiceSample.dimension).map { Float($0 % 7) * seed + 0.25 }
    }

    private func sample(
        _ seed: Float, entry: String = "e1", speaker: String = "Anna", at seconds: TimeInterval = 0
    ) -> VoiceSample {
        VoiceSample(
            embedding: embedding(seed), seconds: 12, entryID: entry, speaker: speaker,
            source: .file, date: Date(timeIntervalSinceReferenceDate: seconds)
        )
    }

    @Test("two samples for one person survive a reload")
    func samplesSurviveReload() async throws {
        let dir = try makeDirectory()
        let anna = UUID()
        let store = SpeakerVoiceStore(directory: dir)
        await store.add(sample(1, entry: "e1"), for: anna)
        await store.add(sample(2, entry: "e2"), for: anna)

        let reloaded = SpeakerVoiceStore(directory: dir)
        let samples = await reloaded.samples(for: anna)
        #expect(samples.map(\.entryID) == ["e1", "e2"])
        #expect(samples.first?.embedding == embedding(1))
        #expect(await reloaded.hasVoice(anna))
    }

    @Test("the voices file keeps embeddings as packed bytes, not decimal arrays")
    func embeddingsAreCompact() async throws {
        let dir = try makeDirectory()
        let store = SpeakerVoiceStore(directory: dir)
        await store.add(sample(1), for: UUID())
        let data = try Data(contentsOf: dir.appending(path: SpeakerVoiceStore.voicesFileName))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let people = try #require(json["people"] as? [String: [[String: Any]]])
        let stored = try #require(people.values.first?.first?["embedding"] as? String)
        #expect(Data(base64Encoded: stored)?.count == VoiceSample.dimension * 4)
    }

    @Test("removing a person drops only their samples, marks and rejections")
    func removePerson() async throws {
        let dir = try makeDirectory()
        let anna = UUID()
        let bruno = UUID()
        let store = SpeakerVoiceStore(directory: dir)
        await store.add(sample(1), for: anna)
        await store.add(sample(2, speaker: "Bruno"), for: bruno)
        await store.markNamedByVoice(entryID: "e1", person: anna, similarity: 0.9, previousSpeaker: "Speaker 1")
        await store.markNamedByVoice(entryID: "e1", person: bruno, similarity: 0.9, previousSpeaker: "Speaker 2")
        await store.reject(entryID: "e2", person: anna)
        await store.removePerson(anna)

        let reloaded = SpeakerVoiceStore(directory: dir)
        #expect(await reloaded.hasVoice(anna) == false)
        #expect(await reloaded.samples(for: bruno).count == 1)
        #expect(await reloaded.state(for: "e1").named.keys.sorted() == [bruno])
        #expect(await reloaded.state(for: "e2") == EntryVoiceState())
    }

    @Test("forget all empties the store and leaves each person's recognition as it was")
    func forgetAll() async throws {
        let dir = try makeDirectory()
        let anna = UUID()
        let store = SpeakerVoiceStore(directory: dir)
        await store.add(sample(1), for: UUID())
        await store.setRecognition(false, for: anna)
        await store.forgetAll()
        let reloaded = SpeakerVoiceStore(directory: dir)
        #expect(await reloaded.voices.isEmpty)
        #expect(await reloaded.recognizes(anna) == false)
    }

    @Test("turning a person's recognition off deletes their voice and keeps it from coming back until turned on")
    func recognitionOffSticks() async throws {
        let dir = try makeDirectory()
        let anna = UUID()
        let bruno = UUID()
        let store = SpeakerVoiceStore(directory: dir)
        await store.add(sample(1), for: anna)
        await store.add(sample(2, speaker: "Bruno"), for: bruno)
        await store.setRecognition(false, for: anna)

        let reloaded = SpeakerVoiceStore(directory: dir)
        let addedWhileOff = await reloaded.add(sample(3, entry: "e2"), for: anna)
        #expect(addedWhileOff == false)
        #expect(await reloaded.hasVoice(anna) == false)
        #expect(await reloaded.recognizes(anna) == false)
        #expect(await reloaded.hasVoice(bruno))

        await reloaded.setRecognition(true, for: anna)
        #expect(await reloaded.add(sample(3, entry: "e2"), for: anna))
        #expect(await reloaded.recognizes(anna))
    }

    @Test("removing a person clears their recognition switch")
    func removePersonClearsSwitch() async throws {
        let anna = UUID()
        let store = SpeakerVoiceStore(directory: try makeDirectory())
        await store.setRecognition(false, for: anna)
        await store.removePerson(anna)
        #expect(await store.recognizes(anna))
    }

    @Test("a person keeps three samples of each kind and the oldest of a kind goes first")
    func capDropsOldestOfKind() async throws {
        let anna = UUID()
        let store = SpeakerVoiceStore(directory: try makeDirectory())
        for index in 0..<5 {
            await store.add(sample(Float(index), entry: "f\(index)", at: TimeInterval(index)), for: anna)
        }
        for index in 0..<2 {
            var far = sample(Float(index), entry: "m\(index)", at: TimeInterval(index))
            far.source = .farSide
            await store.add(far, for: anna)
        }
        let entries = Set(await store.samples(for: anna).map(\.entryID))
        #expect(entries == ["f2", "f3", "f4", "m0", "m1"])
    }

    @Test("a new sample from the same entry replaces the old one, whatever the label is called now")
    func sameEntryReplaces() async throws {
        let anna = UUID()
        let store = SpeakerVoiceStore(directory: try makeDirectory())
        await store.add(sample(1, speaker: "Anna"), for: anna)
        await store.add(sample(3, speaker: "Anna R."), for: anna)
        let samples = await store.samples(for: anna)
        #expect(samples.count == 1)
        #expect(samples.first?.embedding == embedding(3))
    }

    @Test("removing an entry's sample for a person keeps their other samples and other people's")
    func removeByEntryAndPerson() async throws {
        let anna = UUID()
        let bruno = UUID()
        let store = SpeakerVoiceStore(directory: try makeDirectory())
        await store.add(sample(1, entry: "e1"), for: anna)
        await store.add(sample(2, entry: "e2"), for: anna)
        await store.add(sample(3, entry: "e1", speaker: "Bruno"), for: bruno)
        let removed = await store.removeSample(entryID: "e1", person: anna)
        #expect(removed)
        #expect(await store.samples(for: anna).map(\.entryID) == ["e2"])
        #expect(await store.hasVoice(bruno))
    }

    @Test("merge moves a person's samples to the other person")
    func mergeMovesSamples() async throws {
        let dir = try makeDirectory()
        let anna = UUID()
        let annaBis = UUID()
        let store = SpeakerVoiceStore(directory: dir)
        await store.add(sample(1, entry: "e1"), for: anna)
        await store.add(sample(2, entry: "e2"), for: annaBis)
        await store.merge(annaBis, into: anna)

        let reloaded = SpeakerVoiceStore(directory: dir)
        #expect(await reloaded.hasVoice(annaBis) == false)
        #expect(Set(await reloaded.samples(for: anna).map(\.entryID)) == ["e1", "e2"])
    }

    static let badEmbeddings: [[Float]] = [
        [0.5, 0.5], [], [Float](repeating: 0, count: VoiceSample.dimension),
        [Float.nan] + [Float](repeating: 0.1, count: VoiceSample.dimension - 1),
    ]

    @Test("a sample of the wrong length, with a number that isn't finite or with no sound is refused",
          arguments: badEmbeddings)
    func addRefusesBadSample(_ embedding: [Float]) async throws {
        let anna = UUID()
        let store = SpeakerVoiceStore(directory: try makeDirectory())
        var bad = sample(1)
        bad.embedding = embedding
        let added = await store.add(bad, for: anna)
        #expect(added == false)
        #expect(await store.hasVoice(anna) == false)
    }

    @Test("a bad sample on disk is dropped alone and the others are kept")
    func badSampleOnDiskDroppedAlone() async throws {
        let dir = try makeDirectory()
        let anna = UUID()
        let bruno = UUID()
        var short = sample(2, entry: "e2")
        short.embedding = [0.5, 0.5]
        var otherModel = sample(3, entry: "e3")
        otherModel.model = "another"
        let file = SpeakerVoiceStore.VoicesFile(people: [
            anna.uuidString: [sample(1, entry: "e1"), short], bruno.uuidString: [otherModel], "not-a-uuid": [sample(4)],
        ])
        try JSONEncoder().encode(file).write(to: dir.appending(path: SpeakerVoiceStore.voicesFileName))

        let store = SpeakerVoiceStore(directory: dir)
        #expect(await store.samples(for: anna).map(\.entryID) == ["e1"])
        #expect(await store.hasVoice(bruno) == false)
        #expect(await store.voicesFileProblem == nil)
    }

    @Test("a voices file that can't be read is moved aside once and the store starts empty")
    func damagedFileMovedAside() async throws {
        let dir = try makeDirectory()
        let url = dir.appending(path: SpeakerVoiceStore.voicesFileName)
        let damaged = Data("{\"version\": 1, \"people\": [".utf8)
        try damaged.write(to: url)

        let store = SpeakerVoiceStore(directory: dir)
        let aside = dir.appending(path: SpeakerVoiceStore.voicesFileName + ".damaged")
        #expect(await store.voices.isEmpty)
        #expect(await store.voicesFileProblem == .movedAside(aside))
        #expect(try Data(contentsOf: aside) == damaged)
        #expect(await store.add(sample(1), for: UUID()))
        #expect(await SpeakerVoiceStore(directory: dir).voices.count == 1)
    }

    @Test("files from a newer version are never overwritten and the store refuses to write them")
    func newerVersionIsLeftAlone() async throws {
        let dir = try makeDirectory()
        let voicesURL = dir.appending(path: SpeakerVoiceStore.voicesFileName)
        let stateURL = dir.appending(path: SpeakerVoiceStore.stateFileName)
        let newerVoices = Data("{\"version\": 99, \"people\": {}, \"future\": true}".utf8)
        let newerState = Data("{\"version\": 99, \"entries\": {}}".utf8)
        try newerVoices.write(to: voicesURL)
        try newerState.write(to: stateURL)

        let store = SpeakerVoiceStore(directory: dir)
        let added = await store.add(sample(1), for: UUID())
        await store.markNamedByVoice(entryID: "e1", person: UUID(), similarity: 0.9, previousSpeaker: "Speaker 1")
        #expect(added == false)
        #expect(await store.voicesFileProblem == .newerVersion(99))
        #expect(await store.stateFileProblem == .newerVersion(99))
        #expect(try Data(contentsOf: voicesURL) == newerVoices)
        #expect(try Data(contentsOf: stateURL) == newerState)
    }

    @Test("the per-entry state round-trips named, confirmed and rejected")
    func stateRoundTrips() async throws {
        let dir = try makeDirectory()
        let anna = UUID()
        let bruno = UUID()
        let carla = UUID()
        let store = SpeakerVoiceStore(directory: dir)
        await store.markNamedByVoice(
            entryID: "e1", person: anna, similarity: 0.91, previousSpeaker: "Speaker 1",
            at: Date(timeIntervalSinceReferenceDate: 5)
        )
        await store.markNamedByVoice(entryID: "e1", person: bruno, similarity: 0.85, previousSpeaker: "Speaker 2")
        await store.markNamedByVoice(entryID: "e1", person: carla, similarity: 0.83, previousSpeaker: "Speaker 3")
        await store.add(sample(1, entry: "e1", speaker: "Carla"), for: carla)
        let confirmed = await store.confirm(entryID: "e1", person: bruno)
        let rejected = await store.reject(entryID: "e1", person: carla)
        let unknown = await store.confirm(entryID: "e9", person: anna)
        #expect(confirmed?.previousSpeaker == "Speaker 2")
        #expect(rejected?.previousSpeaker == "Speaker 3")
        #expect(unknown == nil)

        let reloaded = SpeakerVoiceStore(directory: dir)
        let state = await reloaded.state(for: "e1")
        #expect(state.named == [
            anna: NamedByVoice(similarity: 0.91, date: Date(timeIntervalSinceReferenceDate: 5), previousSpeaker: "Speaker 1"),
        ])
        #expect(state.rejected == [carla])
        #expect(await reloaded.hasVoice(carla) == false)
    }

    @Test("unassign drops the mark and the entry's sample; clearing marks keeps the rejections")
    func unassignAndClearNamed() async throws {
        let anna = UUID()
        let bruno = UUID()
        let carla = UUID()
        let store = SpeakerVoiceStore(directory: try makeDirectory())
        await store.add(sample(1, entry: "e1"), for: anna)
        await store.add(sample(2, entry: "e2"), for: anna)
        await store.markNamedByVoice(entryID: "e1", person: anna, similarity: 0.9, previousSpeaker: "Speaker 1")
        await store.markNamedByVoice(entryID: "e1", person: bruno, similarity: 0.9, previousSpeaker: "Speaker 2")
        await store.reject(entryID: "e1", person: carla)

        let unassigned = await store.unassign(entryID: "e1", person: anna)
        await store.clearNamed(entryID: "e1")

        #expect(unassigned?.previousSpeaker == "Speaker 1")
        #expect(await store.samples(for: anna).map(\.entryID) == ["e2"])
        #expect(await store.state(for: "e1") == EntryVoiceState(rejected: [carla]))
    }

    @Test("lifting a rejection lets the person be offered again and survives a reload")
    func liftRejection() async throws {
        let dir = try makeDirectory()
        let anna = UUID()
        let carla = UUID()
        let store = SpeakerVoiceStore(directory: dir)
        await store.reject(entryID: "e1", person: anna)
        await store.reject(entryID: "e1", person: carla)
        await store.setRecognition(false, for: carla)

        await store.liftRejection(entryID: "e1", person: anna)

        let reloaded = SpeakerVoiceStore(directory: dir)
        #expect(await reloaded.state(for: "e1").rejected == [carla])
        #expect(await reloaded.entryStates.keys.sorted() == ["e1"])
        #expect(await reloaded.peopleNotRecognized == [carla])
    }

    @Test("merge points marks and rejections at the target and keeps one mark per person")
    func mergeRepointsEntries() async throws {
        let anna = UUID()
        let annaBis = UUID()
        let store = SpeakerVoiceStore(directory: try makeDirectory())
        await store.markNamedByVoice(entryID: "e1", person: annaBis, similarity: 0.95, previousSpeaker: "Speaker 2")
        await store.markNamedByVoice(entryID: "e1", person: anna, similarity: 0.85, previousSpeaker: "Speaker 1")
        await store.reject(entryID: "e2", person: annaBis)
        await store.markNamedByVoice(entryID: "e3", person: annaBis, similarity: 0.9, previousSpeaker: "Speaker 1")
        await store.reject(entryID: "e3", person: anna)

        await store.merge(annaBis, into: anna)

        #expect(await store.state(for: "e1").named.keys.sorted() == [anna])
        #expect(await store.state(for: "e1").named[anna]?.previousSpeaker == "Speaker 2")
        #expect(await store.state(for: "e2").rejected == [anna])
        #expect(await store.state(for: "e3") == EntryVoiceState(rejected: [anna]))
    }

    @Test("purging an entry and pruning drop the state and samples of entries no longer there")
    func purgeAndPrune() async throws {
        let dir = try makeDirectory()
        let anna = UUID()
        let store = SpeakerVoiceStore(directory: dir)
        for entry in ["e1", "e2", "e3"] {
            await store.markNamedByVoice(entryID: entry, person: anna, similarity: 0.9, previousSpeaker: "Speaker 1")
            await store.add(sample(1, entry: entry), for: anna)
        }
        await store.purge(entryID: "e3")
        await store.prune(keeping: ["e1"])

        let reloaded = SpeakerVoiceStore(directory: dir)
        #expect(await reloaded.state(for: "e1").named.count == 1)
        #expect(await reloaded.state(for: "e2") == EntryVoiceState())
        #expect(await reloaded.state(for: "e3") == EntryVoiceState())
        #expect(await reloaded.samples(for: anna).map(\.entryID) == ["e1"])
    }
}
