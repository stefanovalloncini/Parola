import Foundation
import Testing
@testable import ParolaCore

@Suite("Entry audio deletion", .tags(.fileSystem))
struct EntryAudioDeletionTests {
    private let deletedOn = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeLibrary(seams: LibraryStore.TestSeams = LibraryStore.TestSeams()) throws -> (LibraryStore, URL) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-audio-deletion-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (LibraryStore(storeAt: folder, extraIndexer: nil, seams: seams), folder)
    }

    private func makeAudio() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-deletion-audio-\(UUID().uuidString).m4a")
        try Data("fake audio".utf8).write(to: url)
        return url
    }

    private func transcribed() -> Transcript {
        var transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 2, text: "kept words")], language: "en", modelName: "tiny"
        )
        transcript.durationSeconds = 42
        return transcript
    }

    private func names(in bundle: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: bundle.path))
    }

    @Test("deleting the audio removes the media, its copies and its waveform, and keeps the transcript and its facts")
    func deletesMediaKeepsTranscript() async throws {
        let (store, _) = try makeLibrary()
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await store.add(transcript: transcribed(), audioSource: audio, sourceDigest: "digest-1")
        for leftover in ["playback-123-456.m4a", "loudness.peaks", ".replacing-old.m4a"] {
            try Data("x".utf8).write(to: entry.bundleURL.appendingPathComponent(leftover))
        }

        let after = try await store.deleteAudio(of: entry.id, at: deletedOn)

        #expect(try names(in: entry.bundleURL) == ["manifest.json", "transcript.json"])
        #expect(after.audioDeletedAt == deletedOn)
        #expect(after.manifest.audioFilename == nil)
        #expect(after.durationSeconds == 42)
        #expect(after.sourceDigest == "digest-1")
        #expect(after.title == entry.title)
        let loaded = try await store.load(entry.id)
        #expect(loaded.document.audioURL == nil)
        #expect(loaded.document.transcript.text == "kept words")
        #expect(await store.list().first?.audioDeletedAt == deletedOn)
    }

    @Test("a deletion leaves alone a take saved as audio alone, a run that heard no words, a deleted entry and an entry with no audio")
    func refusesWhatItMustNotTouch() async throws {
        let (store, _) = try makeLibrary()
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let untranscribed = try await store.add(
            transcript: Transcript(segments: [], language: "", modelName: ""), audioSource: audio
        )
        let heardNothing = try await store.add(
            transcript: Transcript(segments: [], language: "en", modelName: "tiny"), audioSource: audio
        )
        let trashed = try await store.add(transcript: transcribed(), audioSource: audio)
        try await store.delete(trashed.id)
        let textOnly = try await store.add(transcript: transcribed(), audioSource: nil)

        await #expect(throws: LibraryStore.AudioDeletionRefusal.noWords) { try await store.deleteAudio(of: untranscribed.id) }
        await #expect(throws: LibraryStore.AudioDeletionRefusal.noWords) { try await store.deleteAudio(of: heardNothing.id) }
        await #expect(throws: LibraryStore.AudioDeletionRefusal.inRecentlyDeleted) { try await store.deleteAudio(of: trashed.id) }
        await #expect(throws: LibraryStore.AudioDeletionRefusal.noAudio) { try await store.deleteAudio(of: textOnly.id) }
        #expect(try names(in: untranscribed.bundleURL).contains("audio.m4a"))
        #expect(try names(in: heardNothing.bundleURL).contains("audio.m4a"))
        #expect(try names(in: trashed.bundleURL).contains("audio.m4a"))
    }

    @Test("a transcript that can't be read keeps its audio")
    func unreadableTranscriptKeepsAudio() async throws {
        let (store, _) = try makeLibrary()
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await store.add(transcript: transcribed(), audioSource: audio)
        try Data("{ half a transcript".utf8).write(to: entry.bundleURL.appendingPathComponent("transcript.json"))

        await #expect(throws: LibraryStore.AudioDeletionRefusal.transcriptUnreadable) { try await store.deleteAudio(of: entry.id) }

        #expect(try names(in: entry.bundleURL).contains("audio.m4a"))
        let listed = await store.list().first { $0.id == entry.id }
        #expect(listed?.audioDeletedAt == nil)
        #expect(listed?.manifest.audioFilename == "audio.m4a")
    }

    @Test("a re-read that fails once the files are gone still answers that the audio was deleted")
    func failedRereadStillReportsTheDeletion() async throws {
        let seams = LibraryStore.TestSeams(didRemoveMedia: { bundle in
            try? Data("{ cut short".utf8).write(to: bundle.appendingPathComponent("manifest.json"))
        })
        let (store, _) = try makeLibrary(seams: seams)
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await store.add(transcript: transcribed(), audioSource: audio)

        let after = try await store.deleteAudio(of: entry.id, at: deletedOn)

        #expect(after.audioDeletedAt == deletedOn)
        #expect(after.manifest.audioFilename == nil)
        #expect(try names(in: entry.bundleURL) == ["manifest.json", "transcript.json"])
    }

    @Test("an entry brought in from elsewhere counts as added when this library took it in, whatever date it carries")
    func addedWhenTheLibraryTookItIn() async throws {
        let (elsewhere, _) = try makeLibrary()
        let (store, _) = try makeLibrary()
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let old = try await elsewhere.add(transcript: transcribed(), audioSource: audio)
        let madeOn = Date(timeIntervalSince1970: 1_600_000_000)
        try ParolaDocument.updateManifest(at: old.bundleURL) { $0.createdAt = madeOn }

        let before = Date().addingTimeInterval(-2)
        let adopted = try await store.adopt(parolaBundle: old.bundleURL)

        #expect(adopted.createdAt == madeOn)
        #expect(adopted.addedAt >= before)
        #expect(LibraryEntry.date(inID: "20261223T044500-0a1b") == Date(timeIntervalSince1970: 1_798_001_100))
        #expect(LibraryEntry.date(inID: "an entry named by hand") == nil)
    }

    @Test("audio that goes by age stays when the disk says it is kept, pinned, a favorite or changed since it was judged, or can't say")
    func ageRefusesWhatTheDiskHolds() async throws {
        let (store, folder) = try makeLibrary()
        let elsewhere = LibraryStore(storeAt: folder, extraIndexer: nil, seams: LibraryStore.TestSeams())
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let kept = try await store.add(transcript: transcribed(), audioSource: audio, isFullTranscription: true)
        let pinned = try await store.add(transcript: transcribed(), audioSource: audio, isFullTranscription: true)
        let favorite = try await store.add(transcript: transcribed(), audioSource: audio, isFullTranscription: true)
        let rerun = try await store.add(transcript: transcribed(), audioSource: audio, isFullTranscription: true)
        let untouched = try await store.add(transcript: transcribed(), audioSource: audio, isFullTranscription: true)
        let judged = Dictionary(uniqueKeysWithValues: await store.list().map { ($0.id, $0.manifest) })
        try await elsewhere.setKeepsAudio(true, for: [kept.id])
        try await elsewhere.setPinned(true, for: pinned.id)
        try await elsewhere.setFavoriteSegments([0], for: favorite.id)
        try await elsewhere.replaceTranscriptKeepingPrevious(transcribed(), for: rerun.id)

        for entry in [kept, pinned, favorite, rerun] {
            await #expect(throws: LibraryStore.AudioStays()) { try await store.deleteAudio(of: entry.id, judged: judged[entry.id]) }
            #expect(try names(in: entry.bundleURL).contains("audio.m4a"))
        }
        let list = try Data(contentsOf: store.keptAudioURL)
        try Data("[ half a list".utf8).write(to: store.keptAudioURL)
        await #expect(throws: LibraryStore.AudioStays()) { try await store.deleteAudio(of: untouched.id, judged: judged[untouched.id]) }
        await #expect(throws: (any Error).self, "a list that can't be read is never written over") {
            try await store.setKeepsAudio(true, for: [untouched.id])
        }
        #expect(try names(in: untouched.bundleURL).contains("audio.m4a"))
        try list.write(to: store.keptAudioURL)
        try await store.deleteAudio(of: untouched.id, judged: judged[untouched.id])
        #expect(try !names(in: untouched.bundleURL).contains("audio.m4a"))
    }

    @Test("what vouches for a transcript goes with it: a re-run, a transcript put back or other audio leaves nothing vouched for")
    func proofGoesWithItsTranscript() async throws {
        let (store, _) = try makeLibrary()
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        func vouched(_ id: LibraryEntry.ID) async throws -> Bool { try await store.load(id).entry.isFullyTranscribed }
        let rerun = try await store.add(transcript: transcribed(), audioSource: audio, isFullTranscription: true)
        let remixed = try await store.add(transcript: transcribed(), audioSource: audio, isFullTranscription: true)
        let plain = try await store.add(transcript: transcribed(), audioSource: audio)
        let rerunBefore = try await vouched(rerun.id)
        let plainBefore = try await vouched(plain.id)

        try await store.replaceTranscriptKeepingPrevious(transcribed(), for: rerun.id)
        let afterRerun = try await vouched(rerun.id)
        try await store.setTranscriptionDetails(modelName: "tiny", language: "en", isFullTranscription: true, for: rerun.id)
        let afterVouching = try await vouched(rerun.id)
        try await store.restorePreviousTranscript(of: rerun.id)
        let afterPuttingBack = try await vouched(rerun.id)
        try await store.replaceAudio(of: remixed.id, with: try makeAudio())
        let afterRemix = try await vouched(remixed.id)

        #expect(rerunBefore)
        #expect(!plainBefore)
        #expect(!afterRerun)
        #expect(afterVouching)
        #expect(!afterPuttingBack)
        #expect(!afterRemix)
    }

    @Test("a full transcription cut down by its reader no longer counts as one; a fixed word or two changes nothing")
    func cutTranscriptIsNoLongerFull() async throws {
        let (store, _) = try makeLibrary()
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        func words(_ count: Int) -> Transcript {
            let text = Array(repeating: "word", count: count).joined(separator: " ")
            return Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 60, text: text)], language: "en", modelName: "tiny", durationSeconds: 60)
        }
        let entry = try await store.add(transcript: words(200), audioSource: audio, isFullTranscription: true)
        try await store.updateTranscript(words(190), for: entry.id)
        let afterFixes = try await store.load(entry.id).entry.isFullyTranscribed
        try await store.updateTranscript(words(189), for: entry.id)
        let afterCuts = try await store.load(entry.id).entry.isFullyTranscribed

        #expect(entry.isFullyTranscribed)
        #expect(afterFixes)
        #expect(!afterCuts)
    }

    @Test("a note of unheard audio that can't be read still counts as one")
    func unreadableNoteCounts() throws {
        for note in [#""skippedAudio":"some""#, #""audioTrack":"two""#, #""hasUnsureTrack":"maybe""#] {
            let stored = Data(#"{"segments":[],"language":"en","modelName":"tiny",\#(note)}"#.utf8)
            let transcript = try JSONDecoder().decode(Transcript.self, from: stored)
            #expect(transcript.hasUnsureTrack == true, "\(note)")
        }
    }

    #if os(macOS)
    @Test("media shows as open while another reader has it, and when its folder can't be listed")
    func openMediaShows() async throws {
        let (store, _) = try makeLibrary()
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await store.add(transcript: transcribed(), audioSource: audio)
        let reader = try FileHandle(forReadingFrom: entry.bundleURL.appendingPathComponent("audio.m4a"))

        let whileRead = LibraryStore.mediaIsOpen(in: entry.bundleURL)
        try reader.close()
        let afterwards = LibraryStore.mediaIsOpen(in: entry.bundleURL)
        let unlisted = LibraryStore.mediaIsOpen(in: entry.bundleURL.appendingPathComponent("gone"))

        #expect(whileRead)
        #expect(!afterwards)
        #expect(unlisted)
    }

    @Test("media in use shows as open while other files open and close")
    func openMediaShowsInABusyProcess() async throws {
        let (store, _) = try makeLibrary()
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await store.add(transcript: transcribed(), audioSource: audio)
        let reader = try FileHandle(forReadingFrom: entry.bundleURL.appendingPathComponent("audio.m4a"))
        defer { try? reader.close() }
        let others = (0..<3).map { _ in
            Task.detached {
                while !Task.isCancelled {
                    close(open("/dev/null", O_RDONLY))
                    await Task.yield()
                }
            }
        }
        defer { others.forEach { $0.cancel() } }

        let missed = (0..<40).filter { _ in !LibraryStore.mediaIsOpen(in: entry.bundleURL) }

        #expect(missed.isEmpty)
    }

    @Test("a copy to play that finishes after its entry's audio was deleted is not kept in the entry")
    func lateCopyIsNotKept() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-late-copy-\(UUID().uuidString)", isDirectory: true)
        let bundle = folder.appendingPathComponent("entry.parola", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let staged = folder.appendingPathComponent("copy.m4a")
        try Data("copy".utf8).write(to: staged)
        let gone = bundle.appendingPathComponent("audio.m4a")

        let placed = try PlaybackCopy.place(staged, at: bundle.appendingPathComponent("playback-1-2.m4a"), for: gone)

        #expect(placed == nil)
        #expect(try names(in: bundle).isEmpty)
    }
    #endif

    @Test("stopped after the manifest is written: the entry opens without audio, and the next open clears the file")
    func stopAfterManifestOpensWithoutAudio() async throws {
        let (store, folder) = try makeLibrary()
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await store.add(transcript: transcribed(), audioSource: audio)
        try ParolaDocument.updateManifest(at: entry.bundleURL) {
            $0.audioDeletedAt = deletedOn
            $0.audioFilename = nil
        }

        let relaunched = LibraryStore(storeAt: folder, extraIndexer: nil, seams: LibraryStore.TestSeams())
        let loaded = try await relaunched.load(entry.id)

        #expect(loaded.document.audioURL == nil)
        #expect(loaded.document.transcript.text == "kept words")
        #expect(loaded.entry.audioDeletedAt == deletedOn)
        #expect(try names(in: entry.bundleURL) == ["manifest.json", "transcript.json"])
    }

    @Test("stopped after the file is removed and before the manifest is written: the entry still opens")
    func stopAfterFileOpens() async throws {
        let (store, folder) = try makeLibrary()
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await store.add(transcript: transcribed(), audioSource: audio)
        try FileManager.default.removeItem(at: entry.bundleURL.appendingPathComponent("audio.m4a"))

        let relaunched = LibraryStore(storeAt: folder, extraIndexer: nil, seams: LibraryStore.TestSeams())
        let loaded = try await relaunched.load(entry.id)

        #expect(loaded.document.audioURL == nil)
        #expect(loaded.document.transcript.text == "kept words")
        #expect(await relaunched.list().map(\.id) == [entry.id])
    }

    /// The keys the version-2 reader decodes without `IfPresent`; it ignores keys it doesn't know.
    private struct VersionTwoRequiredKeys: Decodable {
        let version: Int
        let createdAt: Date
        let originalAudioName: String
        let modelName: String
        let language: String
    }

    @Test("a bundle whose audio was deleted stays version 2, so the previous reader opens it")
    func previousReaderOpensIt() async throws {
        let (store, _) = try makeLibrary()
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await store.add(transcript: transcribed(), audioSource: audio)
        try await store.deleteAudio(of: entry.id, at: deletedOn)

        let data = try Data(contentsOf: entry.bundleURL.appendingPathComponent("manifest.json"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let previous = try decoder.decode(VersionTwoRequiredKeys.self, from: data)
        #expect(previous.version == 2)
        #expect(previous.version <= ParolaDocument.Manifest.currentVersion)
        #expect(try ParolaDocument.read(at: entry.bundleURL).manifest.audioDeletedAt == deletedOn)
    }

    @Test("a transcript-only copy of such an entry carries the day its audio was deleted")
    func transcriptOnlyCopyCarriesTheDay() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-copy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let written = try ParolaDocument.write(
            transcript: transcribed(), audioURL: nil, to: folder.appendingPathComponent("copy"), audioDeletedAt: deletedOn
        )

        let read = try ParolaDocument.read(at: written)
        #expect(read.manifest.audioDeletedAt == deletedOn)
        #expect(read.audioURL == nil)
    }
}
