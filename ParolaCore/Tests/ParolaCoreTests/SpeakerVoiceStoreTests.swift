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

    @Test("forgetting one person drops only their samples")
    func forgetOnePerson() async throws {
        let dir = try makeDirectory()
        let anna = UUID()
        let bruno = UUID()
        let store = SpeakerVoiceStore(directory: dir)
        await store.add(sample(1), for: anna)
        await store.add(sample(2, speaker: "Bruno"), for: bruno)
        await store.forget(anna)

        let reloaded = SpeakerVoiceStore(directory: dir)
        #expect(await reloaded.hasVoice(anna) == false)
        #expect(await reloaded.samples(for: bruno).count == 1)
    }

    @Test("forget all empties the store")
    func forgetAll() async throws {
        let dir = try makeDirectory()
        let store = SpeakerVoiceStore(directory: dir)
        await store.add(sample(1), for: UUID())
        await store.forgetAll()
        #expect(await SpeakerVoiceStore(directory: dir).voices.isEmpty)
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

    @Test("a new sample from the same entry and name replaces the old one")
    func sameEntryAndNameReplaces() async throws {
        let anna = UUID()
        let store = SpeakerVoiceStore(directory: try makeDirectory())
        await store.add(sample(1), for: anna)
        await store.add(sample(3), for: anna)
        let samples = await store.samples(for: anna)
        #expect(samples.count == 1)
        #expect(samples.first?.embedding == embedding(3))
    }

    @Test("removing an entry's name drops only the samples from that entry and name")
    func removeByEntryAndName() async throws {
        let anna = UUID()
        let store = SpeakerVoiceStore(directory: try makeDirectory())
        await store.add(sample(1, entry: "e1"), for: anna)
        await store.add(sample(2, entry: "e2"), for: anna)
        let removed = await store.removeSamples(entryID: "e1", speaker: "Anna")
        #expect(removed == 1)
        #expect(await store.samples(for: anna).map(\.entryID) == ["e2"])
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
        await store.markNamedByVoice(
            entryID: "e1", speaker: "Anna", person: UUID(), similarity: 0.9, previousSpeaker: "Speaker 1"
        )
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
            entryID: "e1", speaker: "Anna", person: anna, similarity: 0.91, previousSpeaker: "Speaker 1",
            at: Date(timeIntervalSinceReferenceDate: 5)
        )
        await store.markNamedByVoice(
            entryID: "e1", speaker: "Bruno", person: bruno, similarity: 0.85, previousSpeaker: "Speaker 2"
        )
        await store.markNamedByVoice(
            entryID: "e1", speaker: "Carla", person: carla, similarity: 0.83, previousSpeaker: "Speaker 3"
        )
        let confirmed = await store.confirm(entryID: "e1", speaker: "Bruno")
        let rejected = await store.reject(entryID: "e1", speaker: "Carla")
        #expect(confirmed?.person == bruno)
        #expect(rejected?.previousSpeaker == "Speaker 3")

        let state = await SpeakerVoiceStore(directory: dir).state(for: "e1")
        #expect(state.named == [
            "Anna": NamedByVoice(
                person: anna, similarity: 0.91, date: Date(timeIntervalSinceReferenceDate: 5), previousSpeaker: "Speaker 1"
            ),
        ])
        #expect(state.rejected == [carla])
    }

    @Test("clearing an entry and pruning drop the state of entries no longer there")
    func clearAndPrune() async throws {
        let dir = try makeDirectory()
        let anna = UUID()
        let store = SpeakerVoiceStore(directory: dir)
        for entry in ["e1", "e2", "e3"] {
            await store.markNamedByVoice(
                entryID: entry, speaker: "Anna", person: anna, similarity: 0.9, previousSpeaker: "Speaker 1"
            )
        }
        await store.clear(entryID: "e3")
        await store.prune(keeping: ["e1"])

        let reloaded = SpeakerVoiceStore(directory: dir)
        #expect(await reloaded.state(for: "e1").named.count == 1)
        #expect(await reloaded.state(for: "e2") == EntryVoiceState())
        #expect(await reloaded.state(for: "e3") == EntryVoiceState())
    }
}
