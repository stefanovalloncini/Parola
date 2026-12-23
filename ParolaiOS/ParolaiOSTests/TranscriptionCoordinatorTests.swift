import Foundation
import Testing
@testable import Parola
import ParolaCore

@Suite("TranscriptionCoordinator")
@MainActor
struct TranscriptionCoordinatorTests {
    private func makeCoordinator() throws -> (TranscriptionCoordinator, LibraryStore) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-coord-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let library = LibraryStore(libraryURL: tmp)
        let settings = UserSettings(defaults: temporaryDefaults())
        return (TranscriptionCoordinator(library: library, settings: settings), library)
    }

    @Test("partial event updates livePartialText")
    func partialUpdates() throws {
        let (coord, _) = try makeCoordinator()
        coord.handleStreamingEvent(.partial(text: "hello"))
        #expect(coord.livePartialText == "hello")
        coord.handleStreamingEvent(.partial(text: "hello world"))
        #expect(coord.livePartialText == "hello world")
    }

    @Test("confirmed event appends to liveSegments and clears partial")
    func confirmedAppendsAndClears() throws {
        let (coord, _) = try makeCoordinator()
        coord.handleStreamingEvent(.partial(text: "hello"))
        let segment = TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.")
        coord.handleStreamingEvent(.confirmed(segment))
        #expect(coord.liveSegments.count == 1)
        #expect(coord.liveSegments.first?.text == "Hello.")
        #expect(coord.livePartialText == "")
    }

    @Test("failed event flips phase to failed")
    func failedFlipsPhase() throws {
        let (coord, _) = try makeCoordinator()
        coord.handleStreamingEvent(.failed("boom"))
        #expect(coord.phase == .failed(message: "boom"))
    }

    @Test("file-import failure surfaces the error as a failed phase")
    func fileImportFailureFlipsPhase() throws {
        let (coord, _) = try makeCoordinator()
        let error = PresentedFailure(message: "The file couldn't be opened.")
        coord.reportFileImportFailure(error)
        #expect(coord.phase == .failed(message: "The file couldn't be opened."))
    }

    @Test("reset clears partial, segments, and phase")
    func resetClearsState() throws {
        let (coord, _) = try makeCoordinator()
        coord.handleStreamingEvent(.partial(text: "hi"))
        coord.handleStreamingEvent(.confirmed(TranscriptSegment(id: 0, start: 0, end: 1, text: "Hi.")))
        coord.handleStreamingEvent(.failed("oops"))

        coord.reset()
        #expect(coord.phase == .idle)
        #expect(coord.liveSegments.isEmpty)
        #expect(coord.livePartialText == "")
    }

    @Test("a failed streaming event releases the recording session so Record works again")
    func failedEventReleasesSession() throws {
        let (coord, _) = try makeCoordinator()
        coord.startRecording()
        #expect(coord.isRecordingSessionActive)

        coord.handleStreamingEvent(.failed("engine died"))

        #expect(coord.phase == .failed(message: "engine died"))
        #expect(
            !coord.isRecordingSessionActive,
            "a leaked session leaves the Record button silently dead"
        )
        coord.cancelRecording()
    }

    @Test("a completed model download hands the phase back to the active flow")
    func downloadCompletionRestoresPhase() async throws {
        let (coord, _) = try makeCoordinator()
        let handler = coord.makeDownloadProgressHandler(resumingTo: { .recording })

        handler(0.4)
        var settled = false
        for _ in 0..<100 {
            if case .downloadingModel = coord.phase { settled = true; break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(settled, "mid-download progress should surface as the downloading phase")

        handler(1.0)
        var restored = false
        for _ in 0..<100 {
            if coord.phase == .recording { restored = true; break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(restored, "finishing the download must not leave the phase stuck at downloading")
    }

    @Test("streaming events restore the recording phase after a download stall")
    func streamingEventRestoresRecordingPhase() async throws {
        let (coord, _) = try makeCoordinator()
        let handler = coord.makeDownloadProgressHandler(resumingTo: { .recording })
        handler(0.4)
        var downloading = false
        for _ in 0..<100 {
            if case .downloadingModel = coord.phase { downloading = true; break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(downloading)

        coord.handleStreamingEvent(.partial(text: "speech arrived"))
        #expect(
            coord.phase == .recording,
            "live speech means the mic is up; the sheet must show Finish, not a spinner"
        )
    }

    @Test("finished event after cancelRecording does not persist")
    func cancelRecordingDiscards() async throws {
        let (coord, library) = try makeCoordinator()
        var observed: LibraryEntry?
        coord.onComplete = { entry in observed = entry }

        coord.cancelRecording()
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 0.5, text: "Discarded")],
            language: "en",
            modelName: "openai_whisper-tiny"
        )
        coord.handleStreamingEvent(.finished(transcript), generation: 0)

        try await Task.sleep(for: .milliseconds(100))
        #expect(observed == nil)
        let entries = await library.list()
        #expect(entries.isEmpty)
    }

    @Test("a picked file lands under its own name, as a file import, and its copy is removed")
    func pickedFileLandsUnderItsName() async throws {
        await MockTranscriberRegistry.shared.install(
            engineID: .appleSpeech,
            response: MockTranscriberResponse(segments: [.init(start: 0, end: 1, text: "hello there")])
        )
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-coord-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let library = LibraryStore(libraryURL: tmp.appendingPathComponent("Library", isDirectory: true))
        let settings = UserSettings(defaults: temporaryDefaults())
        settings.modelName = "apple-speech-analyzer"
        let coord = TranscriptionCoordinator(library: library, settings: settings)
        let name = "Interview \(UUID().uuidString.prefix(8))"
        let picked = tmp.appendingPathComponent("\(name).wav")
        try FileManager.default.copyItem(
            at: try #require(Bundle(for: CoordinatorBundleAnchor.self).url(forResource: "sample", withExtension: "wav")),
            to: picked
        )
        let (landings, landing) = AsyncStream.makeStream(of: LibraryEntry.self)
        coord.onComplete = { landing.yield($0) }
        let giveUp = Task {
            try? await Task.sleep(for: .seconds(30))
            landing.finish()
        }

        coord.startFileTranscription(at: picked)
        var landed: LibraryEntry?
        for await entry in landings {
            landed = entry
            break
        }
        giveUp.cancel()
        await MockTranscriberRegistry.shared.clear()

        let entry = try #require(landed, "the picked file never landed")
        #expect(entry.title == name)
        #expect(entry.manifest.source == .file)
        #expect(entry.manifest.originalAudioName == "\(name).wav", "the copy carried the file's own name")
        let temporary = FileManager.default.temporaryDirectory
        let leftovers = try FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("parola-import-") }
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("\(name).wav").path) }
        #expect(leftovers.isEmpty, "the import copy is removed once the entry holds its own")
        #expect(FileManager.default.fileExists(atPath: picked.path), "the user's file stays where it was")
    }

    private final class MeteredPath: DownloadPathMonitoring {
        let isExpensiveOrConstrained = true
    }

    private func pickedCopy(named name: String) throws -> URL {
        let copy = TranscriptionCoordinator.importCopyURL(for: URL(filePath: "/tmp/\(name).wav"))
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: TestAudio.writeWav(samples: 16_000, named: "\(UUID().uuidString).wav"), to: copy)
        return copy
    }

    private func expectKeptWithoutWords(_ library: LibraryStore, copy: URL) async throws -> LibraryEntry {
        let entry = try #require(await library.list().first, "the picked file is gone")
        #expect(try await library.load(entry.id).document.audioURL != nil)
        #expect(entry.modelName.isEmpty)
        #expect(entry.title == copy.deletingPathExtension().lastPathComponent)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        return entry
    }

    @Test("a picked file that can't be transcribed stays in the library, and the message says so")
    func failedPickIsKept() async throws {
        let (coord, library) = try makeCoordinator()
        coord.transcribeFile = { _, _, _ in throw ParolaError.captureUnavailable("boom") }
        let copy = try pickedCopy(named: "Interview")

        _ = await coord.transcribeImportedFile(at: copy)

        let entry = try await expectKeptWithoutWords(library, copy: copy)
        guard case .failed(let message) = coord.phase else { Issue.record("no failure shown"); return }
        #expect(message.contains("“Interview” is in your library"))
        #expect(coord.transcriptionFailure(of: entry.id) != nil, "its page says why")
    }

    @Test("a picked file stays in the library when its model's download is put off", .timeLimit(.minutes(1)))
    func putOffPickIsKept() async throws {
        let (coord, library) = try makeCoordinator()
        let gate = CellularDownloadGate(path: MeteredPath(), isInstalled: { _ in false })
        coord.downloadGate = gate
        let copy = try pickedCopy(named: "Interview")

        let run = Task { await coord.transcribeImportedFile(at: copy) }
        try await pollUntil { gate.pending != nil }
        gate.answer(false)
        _ = await run.value

        _ = try await expectKeptWithoutWords(library, copy: copy)
    }

    @Test("a picked file stays in the library when the person stops its run", .timeLimit(.minutes(1)))
    func stoppedPickIsKept() async throws {
        let (coord, library) = try makeCoordinator()
        var hasBegun = false
        coord.transcribeFile = { _, _, _ in
            await MainActor.run { hasBegun = true }
            try await Task.sleep(for: .seconds(600))
            throw CancellationError()
        }
        let copy = try pickedCopy(named: "Interview")

        let run = Task { await coord.transcribeImportedFile(at: copy) }
        try await pollUntil { hasBegun }
        coord.cancelFileTranscription()
        _ = await run.value

        _ = try await expectKeptWithoutWords(library, copy: copy)
        #expect(coord.phase == .idle)
    }

    @Test("a file run is counted against the model residency while it runs, and not after")
    func fileRunIsCountedByTheResidency() async throws {
        await MockTranscriberRegistry.shared.install(
            engineID: .appleSpeech,
            response: MockTranscriberResponse(segments: [.init(start: 0, end: 1, text: "hello there")])
        )
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-coord-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let library = LibraryStore(libraryURL: tmp.appendingPathComponent("Library", isDirectory: true))
        let settings = UserSettings(defaults: temporaryDefaults())
        settings.modelName = "apple-speech-analyzer"
        let coord = TranscriptionCoordinator(library: library, settings: settings)
        #expect(coord.modelResidency.hasFileSession, "the residency knows the coordinator's session")
        let picked = tmp.appendingPathComponent("counted.wav")
        try FileManager.default.copyItem(
            at: try #require(Bundle(for: CoordinatorBundleAnchor.self).url(forResource: "sample", withExtension: "wav")),
            to: picked
        )
        var duringRun: Int?
        let (landings, landing) = AsyncStream.makeStream(of: LibraryEntry.self)
        coord.onComplete = { [coord] entry in
            duringRun = coord.modelResidency.activeRunCount
            landing.yield(entry)
        }
        let giveUp = Task {
            try? await Task.sleep(for: .seconds(30))
            landing.finish()
        }

        coord.startFileTranscription(at: picked)
        for await _ in landings { break }
        giveUp.cancel()
        try await pollUntil { coord.modelResidency.activeRunCount == 0 }
        await MockTranscriberRegistry.shared.clear()

        #expect(duringRun == 1)
    }

    @Test("a file opened during another's run waits for it, and both are saved", .timeLimit(.minutes(1)))
    func secondFileWaitsItsTurn() async throws {
        let (coord, library) = try makeCoordinator()
        let (held, release) = AsyncStream.makeStream(of: Void.self)
        coord.transcribeFile = { _, _, _ in
            for await _ in held {}
            return Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Words.")], language: "en", modelName: "base")
        }
        let interview = try TestAudio.writeWav(samples: 20_000, named: "\(UUID().uuidString)-Interview.wav")
        let memo = try TestAudio.writeWav(samples: 24_000, named: "\(UUID().uuidString)-Memo.wav")

        let first = Task { await coord.transcribeImportedFile(at: interview) }
        try await pollUntil { if case .transcribing = coord.phase { return true } else { return false } }
        let second = Task { await coord.transcribeImportedFile(at: memo) }
        try await Task.sleep(for: .milliseconds(50))
        release.finish()

        for result in [await first.value, await second.value] {
            if case .saved = result {} else { Issue.record("a file was dropped: \(result)") }
        }
        #expect(await library.list().count == 2)
        #expect(coord.phase == .idle)
    }

    @Test("removing an import copy leaves a file outside an import folder alone")
    func removeImportCopyIsScoped() throws {
        let stray = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-stray-\(UUID().uuidString).m4a")
        try Data("audio".utf8).write(to: stray)
        defer { try? FileManager.default.removeItem(at: stray) }

        TranscriptionCoordinator.removeImportCopy(stray)

        #expect(FileManager.default.fileExists(atPath: stray.path))
    }

    @Test("a file run cancelled during the rules pass saves nothing")
    func cancelDuringRulesPassSavesNothing() async throws {
        let (coord, library) = try makeCoordinator()
        coord.postProcessor = { TranscriptPostProcessor.orthographyOnly }
        let result = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 0.5, text: "Non so perchè")],
            language: "it",
            modelName: "openai_whisper-tiny"
        )
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("parola-cancelled-\(UUID().uuidString).m4a")

        let run = Task { try await coord.saveFileResult(result, audio: audio) }
        run.cancel()

        await #expect(throws: CancellationError.self) { _ = try await run.value }
        #expect(await library.list().isEmpty)
    }

    @Test("a take stopped before capture came up saves nothing and goes back to idle")
    func emptyTakeWithoutAudioIsNotSaved() async throws {
        let (coord, library) = try makeCoordinator()
        var observed: LibraryEntry?
        coord.onComplete = { entry in observed = entry }

        coord.handleStreamingEvent(.finished(Transcript(segments: [], language: "en", modelName: "openai_whisper-tiny")))

        try await Task.sleep(for: .milliseconds(200))
        #expect(observed == nil)
        #expect(coord.phase == .idle)
        #expect(await library.list().isEmpty)
    }

    @Test("a short take with audio but no words is still saved")
    func silentTakeWithAudioIsSaved() async throws {
        let (coord, library) = try makeCoordinator()
        var observed: LibraryEntry?
        coord.onComplete = { entry in observed = entry }
        let audio = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-silent-take-\(UUID().uuidString).m4a")
        try Data("audio".utf8).write(to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }

        coord.handleStreamingEvent(.finished(Transcript(
            segments: [], language: "en", modelName: "openai_whisper-tiny", sourceURL: audio
        )))

        for _ in 0..<50 {
            if observed != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(observed != nil)
        #expect(await library.list().count == 1)
    }

    @Test("finished event saves a transcript-only library entry")
    func finishedPersistsTranscript() async throws {
        let (coord, library) = try makeCoordinator()
        var observed: LibraryEntry?
        coord.onComplete = { entry in observed = entry }

        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 0.5, text: "Hi")],
            language: "en",
            modelName: "openai_whisper-tiny"
        )
        coord.handleStreamingEvent(.finished(transcript))

        for _ in 0..<50 {
            if observed != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(observed != nil)

        let entries = await library.list()
        #expect(entries.count == 1)
        let loaded = try await library.load(entries[0].id)
        #expect(loaded.document.audioURL == nil)
        #expect(loaded.document.transcript.segments.first?.text == "Hi")
    }
}

private final class CoordinatorBundleAnchor {}
