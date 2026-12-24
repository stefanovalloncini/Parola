import Foundation
import Testing
@testable import ParolaCore
@testable import ParolaDictation

@Suite("Dictation history")
struct DictationHistoryTests {
    private static let day: TimeInterval = 86_400

    private func temporaryFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("parola-history-test-\(UUID().uuidString)", isDirectory: true)
    }

    private func record(_ now: Date, age: TimeInterval, audio: Bool = true) -> DictationRecord {
        let id = UUID()
        return DictationRecord(
            id: id, date: now.addingTimeInterval(-age), duration: 3, rawText: "raw", finalText: "text", outcome: .inserted,
            audioFileName: audio ? "\(id.uuidString).m4a" : nil
        )
    }

    private func seed(_ record: DictationRecord, in store: DictationHistoryStore, folder: URL) async throws {
        await store.update(record)
        if let name = record.audioFileName {
            try Data([1, 2, 3]).write(to: folder.appendingPathComponent("audio/\(name)"))
        }
    }

    private func exists(_ folder: URL, _ path: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path)
    }

    @Test("the sweep deletes text and audio at the limit and audio alone after seven days")
    func sweepByAge() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DictationHistoryStore(folder: folder, retention: .thirtyDays)
        let now = Date()
        let old = record(now, age: 40 * Self.day)
        let middle = record(now, age: 10 * Self.day)
        let fresh = record(now, age: 3_600)
        for record in [old, middle, fresh] { try await seed(record, in: store, folder: folder) }

        let kept = await store.sweep(now: now)

        #expect(kept.map(\.id) == [fresh.id, middle.id])
        #expect(!exists(folder, "records/\(old.id.uuidString).json"))
        #expect(!exists(folder, "audio/\(old.audioFileName!)"))
        #expect(exists(folder, "records/\(middle.id.uuidString).json"))
        #expect(!exists(folder, "audio/\(middle.audioFileName!)"))
        #expect(kept.last?.audioFileName == nil)
        #expect(exists(folder, "records/\(fresh.id.uuidString).json"))
        #expect(exists(folder, "audio/\(fresh.audioFileName!)"))
    }

    @Test("the sweep leaves the audio of a record it can't read, as after going back to an older Parola")
    func unreadableRecordKeepsItsAudio() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DictationHistoryStore(folder: folder, retention: .thirtyDays)
        let now = Date()
        let fresh = record(now, age: 3_600)
        try await seed(fresh, in: store, folder: folder)
        try Data(#"{"version":9,"outcome":{"later":{}}}"#.utf8).write(to: folder.appendingPathComponent("records/\(fresh.id.uuidString).json"))
        let orphan = "audio/\(UUID().uuidString).m4a"
        try Data([1]).write(to: folder.appendingPathComponent(orphan))

        await store.sweep(now: now)

        #expect(exists(folder, "audio/\(fresh.audioFileName!)"))
        #expect(!exists(folder, orphan))
    }

    @Test("with Forever the text stays and the audio still goes after seven days")
    func foreverKeepsText() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DictationHistoryStore(folder: folder, retention: .forever)
        let now = Date()
        let ancient = record(now, age: 400 * Self.day)
        let recent = record(now, age: 2 * Self.day)
        for record in [ancient, recent] { try await seed(record, in: store, folder: folder) }

        let kept = await store.sweep(now: now)

        #expect(kept.map(\.id) == [recent.id, ancient.id])
        #expect(!exists(folder, "audio/\(ancient.audioFileName!)"))
        #expect(exists(folder, "audio/\(recent.audioFileName!)"))
        #expect(await store.load().count == 2)
    }

    @Test("an interrupted take keeps its audio through the audio limit and Remove All Audio")
    func interruptedKeepsAudio() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DictationHistoryStore(folder: folder, retention: .thirtyDays)
        let now = Date()
        var interrupted = record(now, age: 10 * Self.day)
        interrupted.interrupted = true
        let finished = record(now, age: 3_600)
        for record in [interrupted, finished] { try await seed(record, in: store, folder: folder) }

        let swept = await store.sweep(now: now)
        #expect(swept.first { $0.id == interrupted.id }?.audioFileName == interrupted.audioFileName)

        let records = await store.removeAllAudio()
        #expect(records.first { $0.id == interrupted.id }?.audioFileName == interrupted.audioFileName)
        #expect(records.first { $0.id == finished.id }?.audioFileName == nil)
        #expect(exists(folder, "audio/\(interrupted.audioFileName!)"))
        #expect(!exists(folder, "audio/\(finished.audioFileName!)"))
    }

    @Test("a password field's take makes no record and its dictation audio is deleted; a fixture is never deleted")
    func secureTakeIsNeverKept() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scratch = folder.appendingPathComponent("\(RecordingScratch.dictationPrefix)-\(UUID().uuidString).wav")
        let fixture = folder.appendingPathComponent("fixture.wav")
        try Data([1]).write(to: scratch)
        try Data([1]).write(to: fixture)
        let store = DictationHistoryStore(folder: folder.appendingPathComponent("history"))

        func report(audio: URL, secure: Bool) -> DictationTakeReport {
            DictationTakeReport(
                endedAt: Date(), duration: 4, target: DictationTarget(processID: 1, bundleID: "app.test", isSecure: secure),
                rawText: "secret", finalText: "secret", outcome: .inserted, details: DictationTakeDetails(audioURL: audio)
            )
        }

        #expect(await store.keep(report(audio: scratch, secure: true)) == nil)
        #expect(!FileManager.default.fileExists(atPath: scratch.path))
        #expect(await store.keep(report(audio: fixture, secure: true)) == nil)
        #expect(FileManager.default.fileExists(atPath: fixture.path))
        #expect(await store.load().isEmpty)
    }
}
