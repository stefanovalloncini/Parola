import Foundation
import Testing
@testable import Parola
import ParolaCore

@Suite("Inflight recovery")
@MainActor
struct InflightRecoveryTests {
    private struct Rig {
        let folder: URL
        let library: LibraryStore
    }

    private func makeRig() throws -> Rig {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-inflight-tests-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("inflight", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return Rig(folder: folder, library: LibraryStore(libraryURL: root))
    }

    private func writeTake(in folder: URL, samples: Int, prefix: String = "parola-mic") throws -> URL {
        let url = folder.appendingPathComponent("\(prefix)-\(UUID().uuidString).wav")
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append(36 + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(16_000)); append(UInt32(32_000)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(bytes)
        data.append(Data((0..<samples).flatMap { index -> [UInt8] in
            let value = Int16(truncatingIfNeeded: (index % 100) * 100)
            return [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
        }))
        try data.write(to: url)
        return url
    }

    private func sweep(_ rig: Rig, inUse: @escaping @Sendable (URL) async -> Bool = { _ in false }) async -> InflightRecovery.Outcome {
        await InflightRecovery.sweep(folder: rig.folder, library: rig.library, isInUse: inUse)
    }

    @Test("An empty take is deleted and never becomes an entry", .timeLimit(.minutes(1)))
    func emptyTakeGoes() async throws {
        let rig = try makeRig()
        let take = try writeTake(in: rig.folder, samples: 100)

        let outcome = await sweep(rig)

        #expect(outcome == .init(recovered: 0, deleted: 1))
        #expect(!FileManager.default.fileExists(atPath: take.path))
        #expect(await rig.library.list().isEmpty)
    }

    @Test("A take already in the library is deleted and not added twice", .timeLimit(.minutes(1)))
    func savedTakeGoes() async throws {
        let rig = try makeRig()
        let take = try writeTake(in: rig.folder, samples: 20_000)
        let digest = try #require(await SourceDigest.digest(of: take))
        _ = try await rig.library.add(
            transcript: Transcript(segments: [], language: "en", modelName: ""),
            audioSource: take, sourceDigest: digest, source: .microphone
        )

        let outcome = await sweep(rig)

        #expect(outcome == .init(recovered: 0, deleted: 1))
        #expect(!FileManager.default.fileExists(atPath: take.path))
        #expect(await rig.library.list().count == 1)
    }

    @Test("A take left by a kill becomes one recovered entry, even if swept twice", .timeLimit(.minutes(1)))
    func recoveredOnce() async throws {
        let rig = try makeRig()
        let take = try writeTake(in: rig.folder, samples: 20_000)

        let first = await sweep(rig)
        let second = await sweep(rig)

        #expect(first == .init(recovered: 1, deleted: 0))
        #expect(second == .init())
        let entries = await rig.library.list()
        #expect(entries.count == 1)
        #expect(entries.first?.title.hasSuffix(String(localized: "(recovered)")) == true)
        #expect(entries.first?.manifest.source == .microphone)
        #expect(!FileManager.default.fileExists(atPath: take.path))
    }

    @Test("The words saved beside a take come back with it", .timeLimit(.minutes(1)))
    func wordsKept() async throws {
        let rig = try makeRig()
        let take = try writeTake(in: rig.folder, samples: 20_000)
        let words = [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello there.")]
        InflightRecovery.writeCheckpoint(.init(segments: words, language: "en", modelName: "base"), for: take)

        _ = await sweep(rig)

        let entry = try #require(await rig.library.list().first)
        let loaded = try await rig.library.load(entry.id)
        #expect(loaded.document.transcript.segments.map(\.text) == ["Hello there."])
        #expect(loaded.entry.holdsLiveText)
        #expect(!FileManager.default.fileExists(atPath: InflightRecovery.checkpointURL(for: take).path))
    }

    @Test("Marks saved beside a take come back as favorites", .timeLimit(.minutes(1)))
    func marksKept() async throws {
        let rig = try makeRig()
        let take = try writeTake(in: rig.folder, samples: 20_000)
        let words = [
            TranscriptSegment(id: 0, start: 0, end: 1, text: "First."),
            TranscriptSegment(id: 1, start: 1, end: 2, text: "Second.")
        ]
        InflightRecovery.writeCheckpoint(
            .init(segments: words, language: "en", modelName: "base", takeMarkers: [1.5]), for: take
        )

        _ = await sweep(rig)

        let entry = try #require(await rig.library.list().first)
        #expect(entry.manifest.takeMarkers == [1.5])
        #expect(entry.manifest.favoriteSegments == [1])
    }

    @Test("Notes saved beside a take come back with it, and alone when the take has no audio", .timeLimit(.minutes(1)))
    func notesKept() async throws {
        let rig = try makeRig()
        let heard = [TakeNote(time: 0.5, text: "Call Marta")]
        let silent = [TakeNote(time: 2, text: "Ask about the budget")]
        for (samples, notes) in [(20_000, heard), (100, silent)] {
            let take = try writeTake(in: rig.folder, samples: samples)
            InflightRecovery.writeCheckpoint(
                .init(segments: [], language: "en", modelName: "base", takeNotes: notes), for: take
            )
        }

        let outcome = await sweep(rig)

        #expect(outcome == .init(recovered: 2, deleted: 0))
        let entries = await rig.library.list()
        #expect(Set(entries.map(\.takeNotes)) == [heard, silent])
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.folder.path).isEmpty)
    }

    @Test("A take the app is still writing is left alone", .timeLimit(.minutes(1)))
    func takeInUseStays() async throws {
        let rig = try makeRig()
        let take = try writeTake(in: rig.folder, samples: 20_000)

        let outcome = await sweep(rig) { $0 == take }

        #expect(outcome == .init())
        #expect(FileManager.default.fileExists(atPath: take.path))
        #expect(await rig.library.list().isEmpty)
    }

    @Test("Scratch that is not a take is deleted", .timeLimit(.minutes(1)))
    func scratchGoes() async throws {
        let rig = try makeRig()
        let scratch = try writeTake(in: rig.folder, samples: 20_000, prefix: RecordingScratch.dictationPrefix)

        let outcome = await sweep(rig)

        #expect(outcome == .init(recovered: 0, deleted: 1))
        #expect(!FileManager.default.fileExists(atPath: scratch.path))
    }

    @Test("Transcribing an entry with no words writes into the same entry", .timeLimit(.minutes(1)))
    func transcribeInPlace() async throws {
        let rig = try makeRig()
        let take = try writeTake(in: rig.folder, samples: 20_000)
        let entry = try await rig.library.add(
            transcript: Transcript(segments: [], language: "auto", modelName: ""),
            audioSource: take, title: "Kept title", source: .microphone
        )
        let loaded = try await rig.library.load(entry.id)
        let settings = UserSettings(defaults: temporaryDefaults())
        let coordinator = TranscriptionCoordinator(library: rig.library, settings: settings)
        coordinator.transcribeFile = { _, _, _ in
            Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Now with words.")],
                language: "en", modelName: "base"
            )
        }
        let audio = try #require(loaded.document.audioURL)

        let replaced = await coordinator.transcribeEntry(entry.id, audio: audio, replacing: EntryEdits(loaded.document))

        #expect(replaced)
        let entries = await rig.library.list()
        #expect(entries.count == 1)
        #expect(entries.first?.id == entry.id)
        #expect(entries.first?.title == "Kept title")
        let after = try await rig.library.load(entry.id)
        #expect(after.document.transcript.segments.map(\.text) == ["Now with words."])
        #expect(coordinator.phase == .idle)
    }

    @Test("Transcribing an entry turns its marks into favorites", .timeLimit(.minutes(1)))
    func transcribeAppliesMarks() async throws {
        let rig = try makeRig()
        let take = try writeTake(in: rig.folder, samples: 20_000)
        let entry = try await rig.library.add(
            transcript: Transcript(segments: [], language: "auto", modelName: ""),
            audioSource: take, source: .microphone, takeMarkers: [0.5]
        )
        let loaded = try await rig.library.load(entry.id)
        let coordinator = makeCoordinator(rig)
        let audio = try #require(loaded.document.audioURL)

        let replaced = await coordinator.transcribeEntry(entry.id, audio: audio, replacing: EntryEdits(loaded.document))

        #expect(replaced)
        #expect(try await rig.library.load(entry.id).entry.manifest.favoriteSegments == [0])
    }

    private func makeCoordinator(_ rig: Rig) -> TranscriptionCoordinator {
        let settings = UserSettings(defaults: temporaryDefaults())
        let coordinator = TranscriptionCoordinator(library: rig.library, settings: settings)
        coordinator.transcribeFile = { _, _, _ in
            Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Words.")], language: "en", modelName: "base")
        }
        return coordinator
    }

    private func addEmptyEntry(_ rig: Rig) async throws -> (LibraryEntry, LoadedEntry) {
        let take = try writeTake(in: rig.folder, samples: 20_000)
        let entry = try await rig.library.add(
            transcript: Transcript(segments: [], language: "auto", modelName: ""), audioSource: take, source: .microphone
        )
        return (entry, try await rig.library.load(entry.id))
    }

    @Test("A finished file import does not block Transcribe", .timeLimit(.minutes(1)))
    func importThenTranscribe() async throws {
        let rig = try makeRig()
        let coordinator = makeCoordinator(rig)
        var imported = 0
        coordinator.onComplete = { _ in imported += 1 }
        coordinator.startFileTranscriptionFromTrustedCopy(at: try writeTake(in: rig.folder, samples: 20_000, prefix: "import"))
        try await pollUntil { imported == 1 && coordinator.phase == .idle }

        let (entry, loaded) = try await addEmptyEntry(rig)
        let audio = try #require(loaded.document.audioURL)
        let replaced = await coordinator.transcribeEntry(entry.id, audio: audio, replacing: EntryEdits(loaded.document))

        #expect(replaced)
    }

    @Test("An old failure does not block Transcribe", .timeLimit(.minutes(1)))
    func staleFailureDoesNotBlock() async throws {
        let rig = try makeRig()
        let coordinator = makeCoordinator(rig)
        coordinator.reportFileImportFailure(CancellationError())
        let (entry, loaded) = try await addEmptyEntry(rig)
        let audio = try #require(loaded.document.audioURL)

        let replaced = await coordinator.transcribeEntry(entry.id, audio: audio, replacing: EntryEdits(loaded.document))

        #expect(replaced)
        #expect(coordinator.phase == .idle)
        #expect(coordinator.entryTranscriptionFailure == nil)
    }

    @Test("A failed Transcribe leaves its message for the entry and the entry untouched", .timeLimit(.minutes(1)))
    func failureIsKept() async throws {
        let rig = try makeRig()
        let coordinator = makeCoordinator(rig)
        coordinator.transcribeFile = { _, _, _ in throw ParolaError.captureUnavailable("boom") }
        let (entry, loaded) = try await addEmptyEntry(rig)
        let audio = try #require(loaded.document.audioURL)

        let replaced = await coordinator.transcribeEntry(entry.id, audio: audio, replacing: EntryEdits(loaded.document))

        #expect(!replaced)
        #expect(coordinator.transcriptionFailure(of: entry.id) != nil)
        #expect(coordinator.transcriptionFailure(of: "another") == nil)
        #expect(coordinator.transcribingEntryID == nil)
        #expect(try await rig.library.load(entry.id).document.transcript.segments.isEmpty)
    }

    @Test("A recovered entry is named after the take's start time", .timeLimit(.minutes(1)))
    func titleUsesStartTime() async throws {
        let rig = try makeRig()
        let take = try writeTake(in: rig.folder, samples: 20_000)
        let started = Date(timeIntervalSince1970: 1_700_000_000)
        InflightRecovery.writeCheckpoint(
            .init(segments: [], language: "en", modelName: "base", startedAt: started), for: take
        )

        _ = await sweep(rig)

        let entry = try #require(await rig.library.list().first)
        #expect(entry.title == InflightRecovery.recoveredTitle(startedAt: started))
    }

    @Test("The banner names a take by its start time, not its file")
    func bannerName() throws {
        let rig = try makeRig()
        let take = try writeTake(in: rig.folder, samples: 100)
        let name = InflightRecovery.takeName(for: take)
        #expect(!name.contains("parola-mic"))
        #expect(TranscriptionCoordinator.runName(for: take) == name)
    }

    @Test("Takes a pre-recovery build left in temp move to the folder; other files stay")
    func legacyTakesRescued() throws {
        let rig = try makeRig()
        let temp = rig.folder.deletingLastPathComponent().appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let take = try writeTake(in: temp, samples: 20_000, prefix: "parola-recording")
        let other = temp.appendingPathComponent("unrelated.wav")
        try Data([0]).write(to: other)

        let moved = InflightRecovery.rescueLegacyTakes(from: temp, into: rig.folder, launchedAt: Date().addingTimeInterval(60))

        #expect(moved == 1)
        #expect(FileManager.default.fileExists(atPath: rig.folder.appendingPathComponent(take.lastPathComponent).path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test("A take made after launch is not rescued")
    func freshTakeStays() throws {
        let rig = try makeRig()
        let temp = rig.folder.deletingLastPathComponent().appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let take = try writeTake(in: temp, samples: 20_000)

        let moved = InflightRecovery.rescueLegacyTakes(from: temp, into: rig.folder, launchedAt: Date().addingTimeInterval(-60))

        #expect(moved == 0)
        #expect(FileManager.default.fileExists(atPath: take.path))
    }
}
