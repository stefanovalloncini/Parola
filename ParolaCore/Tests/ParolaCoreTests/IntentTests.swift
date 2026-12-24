import Testing
import Foundation
import AppIntents
@testable import ParolaCore

@Suite("App Intents")
struct IntentTests {
    private func makeTempStore() throws -> LibraryStore {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-intent-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return LibraryStore(libraryURL: tmp, extraIndexer: nil)
    }

    private func makeTranscript(text: String = "hi") -> Transcript {
        Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 0.5, text: text)],
            language: "en",
            modelName: "tiny"
        )
    }

    private func confirmIntentPosts(
        _ name: Notification.Name,
        when action: () async throws -> Void
    ) async throws {
        try await confirmation("posted \(name.rawValue)") { posted in
            let token = NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: nil
            ) { _ in posted() }
            defer { NotificationCenter.default.removeObserver(token) }
            try await action()
        }
    }

    @Test("StartRecordingIntent posts the start-recording notification")
    func startRecordingIntentPostsNotification() async throws {
        try await confirmIntentPosts(.parolaStartRecording) {
            _ = try await StartRecordingIntent().perform()
        }
    }

    @Test("SummarizeLastTranscriptIntent posts the summarize notification")
    func summarizeIntentPostsNotification() async throws {
        try await confirmIntentPosts(.parolaSummarizeLast) {
            _ = try await SummarizeLastTranscriptIntent().perform()
        }
    }

    @Test("the dictation actions run what the app hooked up, once each, and fail while nothing is")
    @MainActor
    func dictationActionsRunTheAppsHooks() async throws {
        let before = (IntentPerformers.startDictation, IntentPerformers.stopDictation)
        defer { (IntentPerformers.startDictation, IntentPerformers.stopDictation) = before }
        var ran: [String] = []
        IntentPerformers.startDictation = { ran.append("start") }
        IntentPerformers.stopDictation = { ran.append("stop") }

        _ = try await StartDictationIntent().perform()
        _ = try await StopDictationIntent().perform()
        #expect(ran == ["start", "stop"])

        IntentPerformers.startDictation = nil
        await #expect(throws: ParolaIntentError.unavailable) { _ = try await StartDictationIntent().perform() }
        #expect(ran == ["start", "stop"])
    }

    @Test("latest transcript lookup returns the newest entry's text")
    func latestTranscriptTextNewest() async throws {
        let store = try makeTempStore()
        let older = try await store.add(transcript: makeTranscript(text: "old words"), audioSource: nil)
        try ParolaDocument.updateManifest(at: older.bundleURL) {
            $0.createdAt = Date(timeIntervalSinceNow: -3600)
        }
        let newer = try await store.add(transcript: makeTranscript(text: "new words"), audioSource: nil)

        let latest = try await IntentTranscriptLookup.latestTranscriptText(in: store, rescan: true)

        #expect(latest.entryID == newer.id)
        #expect(latest.text == "new words")
    }

    @Test("latest transcript lookup throws on an empty library")
    func latestTranscriptTextEmpty() async throws {
        let store = try makeTempStore()
        await #expect(throws: ParolaIntentError.noTranscripts) {
            _ = try await IntentTranscriptLookup.latestTranscriptText(in: store, rescan: true)
        }
    }

    @Test("latest transcript lookup sees entries written by another store instance")
    func latestTranscriptTextSeesForeignWrites() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-intent-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let reader = LibraryStore(libraryURL: tmp, extraIndexer: nil)
        #expect(await reader.list().isEmpty)

        let writer = LibraryStore(libraryURL: tmp, extraIndexer: nil)
        _ = try await writer.add(transcript: makeTranscript(text: "fresh words"), audioSource: nil)

        let latest = try await IntentTranscriptLookup.latestTranscriptText(in: reader, rescan: true)
        #expect(latest.text == "fresh words")
    }

    @Test("Add to Note appends to the note on the line at a time, or on the last line")
    @available(macOS 26.0, iOS 26.0, *)
    func addToNote() async throws {
        let store = try makeTempStore()
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 4, text: "first"),
                TranscriptSegment(id: 1, start: 4, end: 9, text: "second"),
                TranscriptSegment(id: 2, start: 9, end: 12, text: "third")
            ],
            language: "en", modelName: "tiny"
        )
        let entry = try await store.add(transcript: transcript, audioSource: nil)
        let source = TranscriptEntityLookup.Source(store: store, rescan: false)

        let line = try await TranscriptEntityLookup.addToNote("  call Anna  ", at: 5, of: entry.id, in: source)
        try await TranscriptEntityLookup.addToNote("and Marco", at: 6.5, of: entry.id, in: source)
        let last = try await TranscriptEntityLookup.addToNote("wrap up", at: nil, of: entry.id, in: source)

        let notes = try await store.load(entry.id).entry.segmentNotes
        #expect(line == 1)
        #expect(last == 2)
        #expect(notes == ["1": "call Anna\nand Marco", "2": "wrap up"])
        await #expect(throws: ParolaIntentError.emptyText) {
            try await TranscriptEntityLookup.addToNote("  ", at: nil, of: entry.id, in: source)
        }
    }

    @Test("materialize passes a URL-backed IntentFile through")
    func materializeURLBacked() async throws {
        let src = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-intent-src-\(UUID().uuidString).wav")
        try Data("RIFFfake".utf8).write(to: src)
        defer { try? FileManager.default.removeItem(at: src) }

        let out = try await TranscribeFileIntent.materialize(IntentFile(fileURL: src))
        #expect(out.url == src)
    }

    @Test("materialize writes a data-backed IntentFile to a temp path")
    func materializeDataBacked() async throws {
        let file = IntentFile(data: Data("abc".utf8), filename: "clip.wav")

        let out = try await TranscribeFileIntent.materialize(file)
        defer { try? FileManager.default.removeItem(at: out.url.deletingLastPathComponent()) }

        #expect(out.scoped == false)
        #expect(out.url.lastPathComponent == "clip.wav")
        #expect(try String(contentsOf: out.url, encoding: .utf8) == "abc")
    }

    @Test("releasing a data-backed file removes its scratch folder, and leaves a picked file alone")
    func materializeReleaseCleansUp() async throws {
        let out = try await TranscribeFileIntent.materialize(IntentFile(data: Data("abc".utf8), filename: "clip.wav"))
        let folder = out.url.deletingLastPathComponent()
        #expect(FileManager.default.fileExists(atPath: folder.path))
        out.release()
        let deadline = ContinuousClock.now + .seconds(120)
        var gone = !FileManager.default.fileExists(atPath: folder.path)
        while !gone, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            gone = !FileManager.default.fileExists(atPath: folder.path)
        }
        #expect(gone)

        let src = FileManager.default.temporaryDirectory.appendingPathComponent("parola-intent-keep-\(UUID().uuidString).wav")
        try Data("RIFFfake".utf8).write(to: src)
        defer { try? FileManager.default.removeItem(at: src) }
        try await TranscribeFileIntent.materialize(IntentFile(fileURL: src)).release()
        #expect(FileManager.default.fileExists(atPath: src.path))
    }
}

@MainActor
@Suite("Intent performers", .serialized)
struct IntentPerformerTests {
    @Test("StopRecordingIntent throws when no performer is installed")
    func stopUnavailable() async {
        IntentPerformers.stopRecording = nil
        await #expect(throws: ParolaIntentError.unavailable) {
            _ = try await StopRecordingIntent().perform()
        }
    }

    @Test("StopRecordingIntent returns the performer's transcript text")
    func stopReturnsPerformerText() async throws {
        defer { IntentPerformers.stopRecording = nil }
        IntentPerformers.stopRecording = { "final words" }

        let result = try await StopRecordingIntent().perform()

        let value = Mirror(reflecting: result).children
            .first { $0.label == "value" }
            .flatMap { $0.value as? String }
        #expect(value == "final words")
    }

    @Test("TranscribeFileIntent throws when no performer is installed")
    func transcribeUnavailable() async {
        IntentPerformers.transcribeFile = nil
        let src = URL(fileURLWithPath: "/tmp/parola-intent-nope-\(UUID().uuidString).wav")
        await #expect(throws: ParolaIntentError.unavailable) {
            _ = try await TranscribeFileIntent(file: IntentFile(fileURL: src)).perform()
        }
    }

    @Test("a data-backed run that fails leaves its file where Retry and Reveal expect it; a run that succeeds removes it")
    func scratchSurvivesOnlyAFailure() async throws {
        defer { IntentPerformers.transcribeFile = nil }
        struct Failed: Error {}

        let seen = URLBox()
        IntentPerformers.transcribeFile = { url, _ in
            seen.url = url
            throw Failed()
        }
        await #expect(throws: Failed.self) {
            _ = try await TranscribeFileIntent(file: IntentFile(data: Data("abc".utf8), filename: "clip.wav")).perform()
        }
        let kept = try #require(seen.url)
        defer { try? FileManager.default.removeItem(at: kept.deletingLastPathComponent()) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(FileManager.default.fileExists(atPath: kept.path))

        IntentPerformers.transcribeFile = { url, _ in
            seen.url = url
            return "ok"
        }
        _ = try await TranscribeFileIntent(file: IntentFile(data: Data("abc".utf8), filename: "clip.wav")).perform()
        let done = try #require(seen.url)
        let deadline = ContinuousClock.now + .seconds(120)
        var gone = !FileManager.default.fileExists(atPath: done.path)
        while !gone, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            gone = !FileManager.default.fileExists(atPath: done.path)
        }
        #expect(gone)
    }

    @Test("TranscribeFileIntent hands the picked file URL to the performer")
    func transcribeCallsPerformer() async throws {
        defer { IntentPerformers.transcribeFile = nil }
        let src = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-intent-perform-\(UUID().uuidString).wav")
        try Data("RIFFfake".utf8).write(to: src)
        defer { try? FileManager.default.removeItem(at: src) }

        let received = URLBox()
        IntentPerformers.transcribeFile = { url, _ in
            received.url = url
            return "transcribed"
        }

        _ = try await TranscribeFileIntent(file: IntentFile(fileURL: src)).perform()
        #expect(received.url == src)
    }

    @MainActor
    private final class URLBox {
        var url: URL?
    }
}
