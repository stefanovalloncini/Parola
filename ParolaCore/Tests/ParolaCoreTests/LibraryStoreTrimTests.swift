import AVFoundation
import Foundation
import os
import ParolaTestSupport
import Testing
@testable import ParolaCore

@Suite("Trimming an entry's recording", .tags(.fileSystem))
struct LibraryStoreTrimTests {
    private static let rate = 16_000.0
    private static let trimmedOn = Date(timeIntervalSince1970: 1_800_000_000)

    /// Holds the store for a seam made before it.
    private typealias StoreBox = OSAllocatedUnfairLock<LibraryStore?>

    private struct Library {
        let folder: URL
        let store: LibraryStore

        var trimFolder: URL { folder.appendingPathComponent(LibraryStore.trimFolderName, isDirectory: true) }

        func bundleNames() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".parola") })
        }

        func scratchIsEmpty() -> Bool {
            ((try? FileManager.default.contentsOfDirectory(atPath: trimFolder.path)) ?? []).isEmpty
        }
    }

    private func library(_ seams: LibraryStore.TestSeams = LibraryStore.TestSeams(), box: StoreBox? = nil) throws -> Library {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-trim-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = LibraryStore(storeAt: folder, extraIndexer: nil, seams: seams)
        box?.withLock { $0 = store }
        return Library(folder: folder, store: store)
    }

    private func relaunched(_ library: Library) -> LibraryStore {
        LibraryStore(storeAt: library.folder, extraIndexer: nil, seams: LibraryStore.TestSeams())
    }

    /// Ten seconds of quiet with a loud sample at 7.25 s.
    private static func audio(seconds: Double = 10) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-trim-audio-\(UUID().uuidString).wav")
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate, channels: 1, interleaved: false))
        let frames = AVAudioFrameCount(seconds * Self.rate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try #require(buffer.floatChannelData?[0])
        for index in 0..<Int(frames) { samples[index] = Float(index % 50) / 5_000 }
        let click = Int(7.25 * Self.rate)
        if click < Int(frames) { samples[click] = 0.9 }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
        ]
        do {
            let writer = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try writer.write(from: buffer)
        }
        return url
    }

    private static func words(_ segment: Int, _ tokens: [(String, Double, Double)]) -> [WordTiming] {
        tokens.enumerated().map { index, token in
            WordTiming(id: "\(segment)-\(index)", word: token.0, start: token.1, end: token.2, probability: 1)
        }
    }

    private static let transcript = Transcript(
        segments: [
            TranscriptSegment(id: 0, start: 0.5, end: 1.5, text: "uno due", words: words(0, [("uno", 0.5, 0.9), ("due", 1.0, 1.4)])),
            TranscriptSegment(id: 1, start: 2.2, end: 3.8, text: "zebra", words: words(1, [("zebra", 2.4, 3.6)])),
            TranscriptSegment(id: 2, start: 6, end: 8, text: "tre quattro", words: words(2, [("tre", 6.2, 6.8), ("quattro", 7, 7.8)])),
        ],
        language: "it", modelName: "tiny", durationSeconds: 10
    )

    private func add(to library: Library, flags: [EntryFlag] = [EntryFlag(time: 3), EntryFlag(time: 7.5)]) async throws -> LibraryEntry {
        let source = try Self.audio()
        defer { try? FileManager.default.removeItem(at: source) }
        let entry = try await library.store.add(transcript: Self.transcript, audioSource: source, title: "Riunione")
        return try await library.store.setFlags(flags, for: entry.id)
    }

    private func audioBytes(_ bundle: URL) throws -> Data {
        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: bundle.path).first { $0.hasPrefix("audio.") })
        return try Data(contentsOf: bundle.appendingPathComponent(name))
    }

    private func files(_ bundle: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: bundle.path) {
            out[name] = try Data(contentsOf: bundle.appendingPathComponent(name))
        }
        return out
    }

    @Test("a trim cuts the audio and moves every time with it, and keeps the entry as it was in Recently Deleted")
    func trims() async throws {
        let library = try library()
        let entry = try await add(to: library)
        let before = try audioBytes(entry.bundleURL)

        let outcome = try await library.store.trim(entry.id, removing: [2..<4], at: Self.trimmedOn)

        let loaded = try await library.store.load(entry.id)
        #expect(loaded.document.transcript.segments.map(\.id) == [0, 2])
        #expect(loaded.document.transcript.segments.last?.start == 4)
        #expect(abs((loaded.entry.durationSeconds ?? 0) - 8) < 0.001)
        #expect(loaded.entry.flags.map(\.time) == [5.5])
        #expect(loaded.entry.manifest.contentID != nil)
        #expect(loaded.entry.trimmed == TrimStamp(at: Self.trimmedOn, removedSeconds: 2, originalEntryID: outcome.original.id))
        #expect(loaded.entry.title == "Riunione")
        #expect(outcome.droppedSegments == [1])
        #expect(outcome.droppedFlags == 1)
        let file = try AVAudioFile(forReading: try #require(loaded.document.audioURL))
        #expect(file.length == 128_000)

        let deleted = await library.store.listDeleted()
        #expect(deleted.map(\.id) == [outcome.original.id])
        let original = try #require(deleted.first)
        #expect(original.deletedAt == Self.trimmedOn)
        #expect(original.replacedBy == ReplacedContent(
            entryID: entry.id, contentID: try #require(loaded.entry.manifest.contentID), kind: .beforeTrim, committed: true
        ))
        #expect(try audioBytes(original.bundleURL) == before)
        #expect(original.flags.map(\.time) == [3, 7.5])
        #expect(library.scratchIsEmpty())
        #expect(await relaunched(library).finishInterruptedReplacements() == false)
    }

    @Test("the staged bundle holds one audio file, the one its manifest names")
    func stagedBundleHoldsOneAudio() async throws {
        let seen = OSAllocatedUnfairLock<[String]?>(initialState: nil)
        let box = StoreBox(initialState: nil)
        let library = try library(LibraryStore.TestSeams(trimStep: { step in
            guard step == .newStaged, let folder = box.withLock({ $0 })?.libraryURL else { return }
            let scratch = folder.appendingPathComponent(LibraryStore.trimFolderName)
            let run = try FileManager.default.contentsOfDirectory(atPath: scratch.path).first ?? ""
            let staged = scratch.appendingPathComponent(run).appendingPathComponent("new.parola")
            let names = try FileManager.default.contentsOfDirectory(atPath: staged.path)
            let manifest = try ParolaDocument.read(at: staged).manifest
            seen.withLock { $0 = names.filter { $0.hasPrefix("audio.") } + [manifest.audioFilename ?? "-"] }
        }), box: box)
        let entry = try await add(to: library)
        try Data("x".utf8).write(to: entry.bundleURL.appendingPathComponent("audio.zzz"))

        _ = try await library.store.trim(entry.id, removing: [0..<1])

        #expect(seen.withLock { $0 } == ["audio.wav", "audio.wav"])
    }

    @Test("a crash during the render leaves the entry as it was, and the next launch clears the scratch")
    func crashDuringRender() async throws {
        let library = try library(LibraryStore.TestSeams(trimStep: { step in
            if case .rendering(let fraction) = step, fraction > 0.5 { throw TrimCrash() }
        }))
        let entry = try await add(to: library)
        let before = try files(entry.bundleURL)

        await #expect(throws: TrimCrash.self) { _ = try await library.store.trim(entry.id, removing: [2..<4]) }
        #expect(!library.scratchIsEmpty())

        let store = relaunched(library)
        #expect(await store.finishInterruptedReplacements())
        #expect(try files(entry.bundleURL) == before)
        #expect(!FileManager.default.fileExists(atPath: library.trimFolder.path))
        #expect(await store.listDeleted().isEmpty)
    }

    @Test("a crash after the original is listed and before the swap: the next launch drops the copy")
    func crashBeforeSwap() async throws {
        let library = try library(LibraryStore.TestSeams(trimStep: { if $0 == .originalListed { throw TrimCrash() } }))
        let entry = try await add(to: library)
        let before = try files(entry.bundleURL)
        await #expect(throws: TrimCrash.self) { _ = try await library.store.trim(entry.id, removing: [2..<4]) }
        #expect(try library.bundleNames().count == 2)

        let store = relaunched(library)
        await store.finishInterruptedReplacements()

        #expect(try library.bundleNames() == [entry.bundleURL.lastPathComponent])
        #expect(try files(entry.bundleURL) == before)
        #expect(await store.listDeleted().isEmpty)
    }

    @Test("a crash after the swap: the next launch keeps the copy and marks it")
    func crashAfterSwap() async throws {
        let library = try library(LibraryStore.TestSeams(trimStep: { if $0 == .swapped { throw TrimCrash() } }))
        let entry = try await add(to: library)
        let before = try audioBytes(entry.bundleURL)
        await #expect(throws: TrimCrash.self) { _ = try await library.store.trim(entry.id, removing: [2..<4]) }

        let store = relaunched(library)
        await store.finishInterruptedReplacements()

        let copy = try #require(await store.listDeleted().first)
        #expect(copy.replacedBy?.committed == true)
        #expect(copy.replacedBy?.kind == .beforeTrim)
        #expect(try audioBytes(copy.bundleURL) == before)
        let live = try await store.load(entry.id)
        #expect(live.entry.manifest.contentID == copy.replacedBy?.contentID)
        #expect(!FileManager.default.fileExists(atPath: library.trimFolder.path))
    }

    @Test("a pending copy whose entry is gone is kept, never purged as a duplicate")
    func keepsTheOnlyOriginal() async throws {
        let library = try library(LibraryStore.TestSeams(trimStep: { if $0 == .originalListed { throw TrimCrash() } }))
        let entry = try await add(to: library)
        await #expect(throws: TrimCrash.self) { _ = try await library.store.trim(entry.id, removing: [2..<4]) }
        try FileManager.default.removeItem(at: entry.bundleURL)

        let store = relaunched(library)
        await store.finishInterruptedReplacements()

        let copy = try #require(await store.listDeleted().first)
        #expect(copy.replacedBy?.committed == true)
        #expect(try library.bundleNames() == [copy.bundleURL.lastPathComponent])
    }

    @Test("a save made from the content before a trim is refused; one made from the trimmed content lands")
    func staleSaveIsRefused() async throws {
        let library = try library()
        let entry = try await add(to: library)
        var old = Self.transcript
        old.segments[0].text = "edited before the trim"

        let outcome = try await library.store.trim(entry.id, removing: [2..<4])

        await #expect(throws: LibraryStore.LibraryError.self) {
            try await library.store.updateTranscript(old, for: entry.id, expectingContent: ContentStamp(nil))
        }
        #expect(try await library.store.load(entry.id).document.transcript == outcome.transcript)
        var fresh = outcome.transcript
        fresh.segments[0].text = "edited after"
        try await library.store.updateTranscript(
            fresh, for: entry.id, expectingContent: ContentStamp(outcome.entry.manifest.contentID)
        )
        #expect(try await library.store.load(entry.id).document.transcript.segments[0].text == "edited after")
    }

    @Test("edits that reach the store during the render end up in the original and, mapped, in the result")
    func editsDuringTheRender() async throws {
        let box = StoreBox(initialState: nil)
        let id = OSAllocatedUnfairLock<String?>(initialState: nil)
        let library = try library(LibraryStore.TestSeams(trimRendered: {
            guard let store = box.withLock({ $0 }), let entryID = id.withLock({ $0 }) else { return }
            _ = try? await store.setFlags([EntryFlag(time: 9)], for: entryID)
            _ = try? await store.mutateTranscript(for: entryID) { $0.segments[2].text = "tre quattro!" }
        }), box: box)
        let entry = try await add(to: library)
        id.withLock { $0 = entry.id }

        let outcome = try await library.store.trim(entry.id, removing: [2..<4])

        let live = try await library.store.load(entry.id)
        #expect(live.entry.flags.map(\.time) == [7])
        #expect(live.document.transcript.segments.last?.text == "tre quattro!")
        let original = try ParolaDocument.read(at: outcome.original.bundleURL)
        #expect(original.manifest.flags?.map(\.time) == [9])
        #expect(original.transcript.segments.last?.text == "tre quattro!")
    }

    @Test("audio replaced during the render stops the trim with nothing changed")
    func audioChangedDuringTheRender() async throws {
        let box = StoreBox(initialState: nil)
        let id = OSAllocatedUnfairLock<String?>(initialState: nil)
        let library = try library(LibraryStore.TestSeams(trimRendered: {
            guard let store = box.withLock({ $0 }), let entryID = id.withLock({ $0 }),
                  let other = try? Self.audio(seconds: 10) else { return }
            try? await store.replaceAudio(of: entryID, with: other)
        }), box: box)
        let entry = try await add(to: library)
        id.withLock { $0 = entry.id }
        let transcriptBefore = try Data(contentsOf: entry.bundleURL.appendingPathComponent("transcript.json"))

        await #expect(throws: TrimRefusal.audioChanged) { _ = try await library.store.trim(entry.id, removing: [2..<4]) }

        #expect(try Data(contentsOf: entry.bundleURL.appendingPathComponent("transcript.json")) == transcriptBefore)
        #expect(try library.bundleNames().count == 1)
        #expect(library.scratchIsEmpty())
        #expect(await library.store.listDeleted().isEmpty)
    }

    @Test("a rendered file of the wrong length is refused and changes nothing")
    func wrongLengthIsRefused() async throws {
        let box = StoreBox(initialState: nil)
        let library = try library(LibraryStore.TestSeams(trimRendered: {
            guard let folder = box.withLock({ $0 })?.libraryURL else { return }
            let scratch = folder.appendingPathComponent(LibraryStore.trimFolderName)
            guard let run = try? FileManager.default.contentsOfDirectory(atPath: scratch.path).first,
                  let short = try? Self.audio(seconds: 5) else { return }
            let rendered = scratch.appendingPathComponent(run).appendingPathComponent("audio.wav")
            try? FileManager.default.removeItem(at: rendered)
            try? FileManager.default.moveItem(at: short, to: rendered)
        }), box: box)
        let entry = try await add(to: library)
        let before = try files(entry.bundleURL)

        await #expect(throws: TrimRefusal.wrongLength) { _ = try await library.store.trim(entry.id, removing: [2..<4]) }

        #expect(try files(entry.bundleURL) == before)
        #expect(try library.bundleNames().count == 1)
        #expect(library.scratchIsEmpty())
    }

    @Test("a write that fails before the swap leaves the entry, no copy and no scratch")
    func diskFull() async throws {
        let library = try library(LibraryStore.TestSeams(trimStep: { step in
            if step == .newStaged { throw POSIXError(.ENOSPC) }
        }))
        let entry = try await add(to: library)
        let before = try files(entry.bundleURL)

        await #expect(throws: POSIXError.self) { _ = try await library.store.trim(entry.id, removing: [2..<4]) }

        #expect(try files(entry.bundleURL) == before)
        #expect(try library.bundleNames() == [entry.bundleURL.lastPathComponent])
        #expect(await library.store.listDeleted().isEmpty)
        #expect(library.scratchIsEmpty())
    }

    @Test("no room for the trimmed file refuses before anything is written")
    func noRoom() async throws {
        let library = try library()
        let entry = try await add(to: library)

        await #expect(throws: TrimRefusal.notEnoughRoom) {
            _ = try await library.store.trim(entry.id, removing: [2..<4], hasRoom: { _ in false })
        }
        #expect(!FileManager.default.fileExists(atPath: library.trimFolder.path))
    }

    @Test("a word only in the cut is no longer found")
    func cutWordsLeaveSearch() async throws {
        let library = try library()
        let entry = try await add(to: library)
        #expect(await library.store.search("zebra").map(\.entryID) == [entry.id])

        _ = try await library.store.trim(entry.id, removing: [2..<4])

        #expect(await library.store.search("zebra").isEmpty)
        #expect(await library.store.search("quattro").map(\.entryID) == [entry.id])
    }

    @Test("undo puts the original back and moves the trimmed version aside; redo trims it again")
    func restoresBothWays() async throws {
        let library = try library()
        let entry = try await add(to: library)
        let originalAudio = try audioBytes(entry.bundleURL)
        let trim = try await library.store.trim(entry.id, removing: [2..<4], at: Self.trimmedOn)
        let trimmedAudio = try audioBytes(entry.bundleURL)
        try await library.store.setSummary(Summary(text: "Scritto dopo."), for: entry.id)

        let undo = try await library.store.restoreReplacedContent(of: entry.id, from: trim.original.id)

        let back = try await library.store.load(entry.id)
        #expect(try audioBytes(entry.bundleURL) == originalAudio)
        #expect(back.document.transcript.segments.map(\.id) == [0, 1, 2])
        #expect(back.entry.trimmed == nil)
        #expect(back.entry.replacedBy == nil)
        #expect(undo.replaced.replacedBy?.kind == .afterTrim)
        #expect(try ParolaDocument.read(at: undo.replaced.bundleURL).transcript.summary?.text == "Scritto dopo.")
        #expect(await library.store.listDeleted().map(\.id) == [undo.replaced.id])

        let redo = try await library.store.restoreReplacedContent(of: entry.id, from: undo.replaced.id)

        let again = try await library.store.load(entry.id)
        #expect(try audioBytes(entry.bundleURL) == trimmedAudio)
        #expect(again.document.transcript.summary?.text == "Scritto dopo.")
        #expect(redo.replaced.replacedBy?.kind == .beforeTrim)
        #expect(again.entry.trimmed?.originalEntryID == redo.replaced.id)
        #expect(try audioBytes(redo.replaced.bundleURL) == originalAudio)
        #expect(await library.store.listDeleted().map(\.id) == [redo.replaced.id])
    }

    @Test("a restore keeps the entry's filing and takes everything else from the copy")
    func restoreKeepsFiling() async throws {
        let library = try library()
        let entry = try await add(to: library)
        let trim = try await library.store.trim(entry.id, removing: [2..<4])
        let folder = UUID()
        try await library.store.renameEntry(entry.id, to: "Nuovo titolo")
        try await library.store.setLabels(["lavoro"], for: entry.id)
        try await library.store.setPinned(true, for: entry.id)
        try await library.store.setKeepsAudio(true, for: entry.id)
        _ = try await library.store.setFolder(folder, for: [entry.id])

        let restored = try await library.store.restoreReplacedContent(of: entry.id, from: trim.original.id).entry

        #expect(restored.title == "Nuovo titolo")
        #expect(restored.labels == ["lavoro"])
        #expect(restored.pinned)
        #expect(restored.keepsAudio)
        #expect(restored.folderID == folder)
        #expect(restored.createdAt == entry.createdAt)
        #expect(restored.flags.map(\.time) == [3, 7.5])
        #expect(abs((restored.durationSeconds ?? 0) - 10) < 0.001)
    }

    @Test("a copy put back is no longer linked, so it can't be restored from")
    func putBackUnlinks() async throws {
        let library = try library()
        let entry = try await add(to: library)
        let trim = try await library.store.trim(entry.id, removing: [2..<4])

        try await library.store.restore(trim.original.id)

        let putBack = try #require(await library.store.list().first { $0.id == trim.original.id })
        #expect(putBack.replacedBy == nil)
        await #expect(throws: TrimRefusal.originalGone) {
            _ = try await library.store.restoreReplacedContent(of: entry.id, from: trim.original.id)
        }
    }

    @Test("deleting the entry's audio deletes it from the copies the trim made")
    func deletesAudioOfCopies() async throws {
        let library = try library()
        let entry = try await add(to: library)
        let trim = try await library.store.trim(entry.id, removing: [2..<4])

        let done = await library.store.deleteAudioOfReplacedCopies(of: entry.id, at: Self.trimmedOn)

        #expect(done == [trim.original.id])
        let copy = try #require(await library.store.listDeleted().first)
        #expect(copy.audioDeletedAt == Self.trimmedOn)
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: copy.bundleURL.path)).contains { $0.hasPrefix("audio.") })
    }

    @Test("the transcript Transcribe Again replaced moves with the trim")
    func previousTranscriptMoves() async throws {
        let library = try library()
        let entry = try await add(to: library)
        var newer = Self.transcript
        newer.modelName = "large"
        try await library.store.replaceTranscriptKeepingPrevious(newer, for: entry.id)

        _ = try await library.store.trim(entry.id, removing: [2..<4])

        let previous = try #require(try await library.store.previousTranscript(of: entry.id))
        #expect(previous.segments.map(\.id) == [0, 2])
        #expect(previous.segments.last?.start == 4)
    }

    @Test("audio that reads shorter than the entry says is refused and nothing changes")
    func readsShortIsRefused() async throws {
        let library = try library()
        let entry = try await add(to: library)
        let short = try Self.audio(seconds: 5)
        let audio = entry.bundleURL.appendingPathComponent("audio.wav")
        try FileManager.default.removeItem(at: audio)
        try FileManager.default.moveItem(at: short, to: audio)
        let before = try files(entry.bundleURL)

        await #expect(throws: TrimRefusal.readsShort) { _ = try await library.store.trim(entry.id, removing: [2..<4]) }

        #expect(try files(entry.bundleURL) == before)
        #expect(try library.bundleNames().count == 1)
        #expect(library.scratchIsEmpty())
    }

    @Test("a cut of words marks the summary, action items and chat; writing one again clears its mark")
    func rewritingClearsStaleMarks() async throws {
        let library = try library()
        let entry = try await add(to: library)
        try await library.store.setSummary(Summary(text: "Prima."), for: entry.id)
        try await library.store.setActionItems([ActionItem(task: "Chiamare Anna")], for: entry.id)
        try await library.store.setChatHistory([ChatMessage(role: .user, text: "Ciao?")], for: entry.id)

        _ = try await library.store.trim(entry.id, removing: [2..<4])

        let marked = try await library.store.load(entry.id).document.transcript
        #expect(marked.staleAfterTrim == [.summary, .actionItems, .chat])
        #expect(marked.summary?.text == "Prima.")
        try await library.store.setSummary(Summary(text: "Dopo."), for: entry.id)
        try await library.store.setChatHistory([], for: entry.id)
        let rewritten = try await library.store.load(entry.id).document.transcript
        #expect(rewritten.staleAfterTrim == [.actionItems])
    }

    @Test("nothing to remove, an entry in Recently Deleted and one without audio are refused")
    func refusals() async throws {
        let library = try library()
        let entry = try await add(to: library)
        await #expect(throws: TrimRefusal.nothingToRemove) { _ = try await library.store.trim(entry.id, removing: [12..<14]) }
        let bare = try await library.store.add(transcript: Self.transcript, audioSource: nil)
        await #expect(throws: TrimRefusal.noAudio) { _ = try await library.store.trim(bare.id, removing: [2..<4]) }
        try await library.store.delete(entry.id)
        await #expect(throws: TrimRefusal.inRecentlyDeleted) { _ = try await library.store.trim(entry.id, removing: [2..<4]) }
    }
}

extension LibraryStoreTrimTests {
    private static func wait(for semaphore: DispatchSemaphore) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                _ = semaphore.wait(timeout: .now() + 10)
                continuation.resume()
            }
        }
    }

    @Test("a load that decodes across a restore's swap doesn't leave the swapped-out transcript in the cache")
    func restoreMovesTheCacheBeforeItSuspends() async throws {
        let armed = OSAllocatedUnfairLock(initialState: false)
        let holding = OSAllocatedUnfairLock(initialState: false)
        let decoding = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let library = try library(LibraryStore.TestSeams(
            didDecodeDocument: {
                guard armed.withLock({ let was = $0; $0 = false; return was }) else { return }
                holding.withLock { $0 = true }
                decoding.signal()
                _ = release.wait(timeout: .now() + 10)
            },
            trimStep: { step in
                if step == .swapped, holding.withLock({ let was = $0; $0 = false; return was }) { release.signal() }
            }
        ))
        let entry = try await add(to: library)
        let trim = try await library.store.trim(entry.id, removing: [2..<4])

        armed.withLock { $0 = true }
        let loading = Task { try await library.store.load(entry.id) }
        await Self.wait(for: decoding)
        _ = try await library.store.restoreReplacedContent(of: entry.id, from: trim.original.id)
        _ = try await loading.value

        let cached = try await library.store.load(entry.id)
        #expect(cached.document.transcript.segments.map(\.id) == [0, 1, 2])
    }
}

extension LibraryStoreTrimTests {
    @Test("a trim or a restore whose entry can't be read back after the swap still answers with what it did")
    func outcomeSurvivesAnUnreadableManifest() async throws {
        let breaking = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let library = try library(LibraryStore.TestSeams(trimStep: { step in
            guard step == .swapped, let manifest = breaking.withLock({ $0 }) else { return }
            try Data("{".utf8).write(to: manifest)
        }))
        let entry = try await add(to: library)
        let manifest = entry.bundleURL.appendingPathComponent("manifest.json")
        breaking.withLock { $0 = manifest }

        let trim = try await library.store.trim(entry.id, removing: [2..<4])

        #expect(trim.entry.manifest.contentID != nil)
        #expect(trim.entry.manifest.trimmed?.originalEntryID == trim.original.id)
        #expect(trim.original.replacedBy?.kind == .beforeTrim)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(trim.entry.manifest).write(to: manifest)

        let restore = try await library.store.restoreReplacedContent(of: entry.id, from: trim.original.id)

        #expect(restore.entry.manifest.contentID != trim.entry.manifest.contentID)
        #expect(restore.replaced.replacedBy?.kind == .afterTrim)
    }
}

extension LibraryStoreTrimTests {
    @Test("without clones, every file of the copied original is flushed to disk before the copy is listed")
    func copiedOriginalIsFlushed() async throws {
        let flushed = OSAllocatedUnfairLock<[String]>(initialState: [])
        let atListing = OSAllocatedUnfairLock<Set<String>?>(initialState: nil)
        let library = try library(LibraryStore.TestSeams(
            trimStep: { step in
                guard step == .originalStaged else { return }
                let names = Set(flushed.withLock { $0 })
                atListing.withLock { $0 = names }
            },
            copiesBundles: true,
            didFlush: { url in flushed.withLock { $0.append(url.pathComponents.suffix(2).joined(separator: "/")) } }
        ))
        let entry = try await add(to: library)

        _ = try await library.store.trim(entry.id, removing: [2..<4])

        let names = try #require(atListing.withLock { $0 })
        #expect(names.isSuperset(of: ["original.parola/audio.wav", "original.parola/transcript.json", "original.parola/manifest.json"]))
    }
}

extension LibraryStoreTrimTests {
    @Test("Delete Audio leaves the audio of a copy that was put back while it waited for the copy's turn")
    func putBackCopyKeepsItsAudio() async throws {
        let library = try library()
        let entry = try await add(to: library)
        let trim = try await library.store.trim(entry.id, removing: [2..<4])
        await library.store.beginMutation(of: trim.original.id)

        let deleting = Task { await library.store.deleteAudioOfReplacedCopies(of: entry.id) }
        while await library.store.queuedMutationCount == 0 { await Task.yield() }
        try await library.store.restore(trim.original.id)
        await library.store.endMutation(of: trim.original.id)

        #expect(await deleting.value.isEmpty)
        let putBack = try #require(await library.store.list().first { $0.id == trim.original.id })
        #expect(putBack.audioDeletedAt == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: putBack.bundleURL.path).contains("audio.wav"))
    }
}

extension LibraryStoreTrimTests {
    @Test("a failure before the swap keeps the scratch while the listed copy won't go, so the next launch settles it")
    func scratchOutlivesACopyThatWontGo() async throws {
        let box = StoreBox(initialState: nil)
        let locked = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let library = try library(LibraryStore.TestSeams(trimStep: { step in
            guard let folder = box.withLock({ $0 })?.libraryURL else { return }
            if step == .originalListed {
                for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasSuffix(".parola") {
                    let manifest = folder.appendingPathComponent(name).appendingPathComponent("manifest.json")
                    guard String(decoding: try Data(contentsOf: manifest), as: UTF8.self).contains("replacedBy") else { continue }
                    try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: manifest.path)
                    locked.withLock { $0 = manifest }
                }
            }
            if step == .newStaged { throw POSIXError(.ENOSPC) }
        }), box: box)
        let entry = try await add(to: library)

        await #expect(throws: POSIXError.self) { _ = try await library.store.trim(entry.id, removing: [2..<4]) }

        let manifest = try #require(locked.withLock { $0 })
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: manifest.path)
        #expect(!library.scratchIsEmpty())
        #expect(await relaunched(library).finishInterruptedReplacements())
        #expect(try library.bundleNames() == [entry.bundleURL.lastPathComponent])
    }
}

extension LibraryStoreTrimTests {
    private static func videoTranscript(seconds: Double) -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0.5, end: 0.9, text: "uno", words: words(0, [("uno", 0.5, 0.9)])),
                TranscriptSegment(id: 1, start: 1.05, end: 1.2, text: "zebra", words: words(1, [("zebra", 1.05, 1.2)])),
                TranscriptSegment(id: 2, start: 2.0, end: 3.2, text: "tre quattro", words: words(2, [("tre", 2.0, 2.5), ("quattro", 2.7, 3.2)])),
            ],
            language: "it", modelName: "tiny", durationSeconds: seconds
        )
    }

    private func addVideo(
        to library: Library, _ spec: TestVideo.Spec = TestVideo.Spec(seconds: 4), damaged: Int? = nil, name: String = "talk.mp4",
        transcript: Transcript? = nil
    ) async throws -> LibraryEntry {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-trim-video-\(UUID().uuidString)-\(name)")
        defer { try? FileManager.default.removeItem(at: url) }
        try await TestVideo.write(spec, to: url)
        if let damaged { try await TestVideo.damageFrame(in: url, from: damaged) }
        let words = transcript ?? Self.videoTranscript(seconds: spec.seconds)
        return try await library.store.add(transcript: words, audioSource: url, title: "Video")
    }

    private final class Holds: Sendable {
        private let counts = OSAllocatedUnfairLock(initialState: (taken: 0, ended: 0))

        var keepAwake: KeepAwake {
            KeepAwake { _ in
                self.counts.withLock { $0.taken += 1 }
                return { self.counts.withLock { $0.ended += 1 } }
            }
        }

        var taken: Int { counts.withLock { $0.taken } }
        var ended: Int { counts.withLock { $0.ended } }
    }

    @Test("a video is cut where asked: the kept frames and clicks land where the plan puts them, and the length comes from the file")
    func trimsAVideo() async throws {
        let library = try library()
        let entry = try await addVideo(to: library)
        let before = try audioBytes(entry.bundleURL)

        let outcome = try await library.store.trim(entry.id, removing: [0..<0.41, 1.0..<1.26, 3.5..<4], at: Self.trimmedOn)

        #expect(abs(outcome.plan.removedSeconds - (0.41 + 0.26 + 0.5)) < 1e-6)
        let loaded = try await library.store.load(entry.id)
        let media = try #require(loaded.document.audioURL)
        #expect(media.lastPathComponent == "audio.mp4")
        let readout = try await TestVideo.read(media)
        #expect(readout.videoTracks == 1)
        #expect(readout.storedFrames == readout.frames.count)
        let numbers = readout.frames.map(\.number)
        #expect(numbers == Array(12..<30) + Array(37..<105))
        #expect(readout.clicks.count == 5)
        let duration = try await AVURLAsset(url: media).load(.duration).seconds
        #expect(abs((loaded.entry.durationSeconds ?? 0) - duration) < 1e-9)
        #expect(abs((loaded.document.transcript.durationSeconds ?? 0) - duration) < 1e-9)
        #expect(loaded.document.transcript.segments.map(\.id) == [0, 2])
        #expect(try audioBytes(outcome.original.bundleURL) == before)
        #expect(library.scratchIsEmpty())
    }

    @Test("a crash while the picture renders leaves the entry as it was, and the next launch clears the scratch")
    func videoCrashDuringRender() async throws {
        let library = try library(LibraryStore.TestSeams(trimStep: { step in
            if case .rendering(let fraction) = step, fraction > 0.5 { throw TrimCrash() }
        }))
        let entry = try await addVideo(to: library)
        let before = try files(entry.bundleURL)

        await #expect(throws: TrimCrash.self) { _ = try await library.store.trim(entry.id, removing: [1..<2]) }
        #expect(!library.scratchIsEmpty())

        let store = relaunched(library)
        #expect(await store.finishInterruptedReplacements())
        #expect(try files(entry.bundleURL) == before)
        #expect(!FileManager.default.fileExists(atPath: library.trimFolder.path))
        #expect(await store.listDeleted().isEmpty)
    }

    @Test("a rendered movie that hides cut frames behind its edits is refused and changes nothing")
    func hiddenFramesAreRefused() async throws {
        let box = StoreBox(initialState: nil)
        let live = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let library = try library(LibraryStore.TestSeams(trimRendered: {
            guard let folder = box.withLock({ $0 })?.libraryURL, let source = live.withLock({ $0 }) else { return }
            let scratch = folder.appendingPathComponent(LibraryStore.trimFolderName)
            guard let run = try? FileManager.default.contentsOfDirectory(atPath: scratch.path).first else { return }
            let rendered = scratch.appendingPathComponent(run).appendingPathComponent("audio.mp4")
            try? await Self.passThrough(source, keeping: [0..<1.0, 1.26..<4], sound: rendered)
        }), box: box)
        let entry = try await addVideo(to: library)
        live.withLock { $0 = entry.bundleURL.appendingPathComponent("audio.mp4") }
        let before = try files(entry.bundleURL)

        await #expect(throws: TrimRefusal.wrongLength) { _ = try await library.store.trim(entry.id, removing: [1.0..<1.26]) }

        #expect(try files(entry.bundleURL) == before)
        #expect(try library.bundleNames().count == 1)
        #expect(library.scratchIsEmpty())
    }

    /// Lays the kept stretches of `source`'s picture end to end without encoding them, over `sound`'s whole sound track,
    /// and puts the result where `sound` was: every frame shown is right, but the cut frames stay stored behind the edits.
    private static func passThrough(_ source: URL, keeping kept: [Range<Double>], sound: URL) async throws {
        let picture = AVURLAsset(url: source)
        let heard = AVURLAsset(url: sound)
        let composition = AVMutableComposition()
        let videoTrack = try #require(try await picture.loadTracks(withMediaType: .video).first)
        let soundTrack = try #require(try await heard.loadTracks(withMediaType: .audio).first)
        let video = try #require(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        var at = CMTime.zero
        for range in kept {
            let span = CMTimeRange(start: CMTime(seconds: range.lowerBound, preferredTimescale: 3_000), end: CMTime(seconds: range.upperBound, preferredTimescale: 3_000))
            try video.insertTimeRange(span, of: videoTrack, at: at)
            at = CMTimeAdd(at, span.duration)
        }
        let audio = try #require(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        try audio.insertTimeRange(CMTimeRange(start: .zero, duration: try await heard.load(.duration)), of: soundTrack, at: .zero)
        let out = sound.deletingLastPathComponent().appendingPathComponent("passthrough.mp4")
        let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        try await session.export(to: out, as: .mp4)
        let stored = try #require(try await AVURLAsset(url: out).loadTracks(withMediaType: .video).first)
        let shown = try await VideoFrames.load(stored)
        try #require(shown.stored > shown.count, "the export hid no frames")
        try FileManager.default.removeItem(at: sound)
        try FileManager.default.moveItem(at: out, to: sound)
    }

    @Test("a frame that won't decode stops the trim: the entry, the library and the scratch are as they were")
    func damagedPictureIsRefused() async throws {
        let library = try library()
        let entry = try await addVideo(to: library, damaged: 45)
        let before = try files(entry.bundleURL)

        await #expect(throws: TrimRefusal.unreadablePicture) { _ = try await library.store.trim(entry.id, removing: [3.5..<4]) }

        #expect(try files(entry.bundleURL) == before)
        #expect(try library.bundleNames().count == 1)
        #expect(await library.store.listDeleted().isEmpty)
        #expect(library.scratchIsEmpty())
    }

    @Test("the room asked for counts the picture, and no room refuses before anything is written")
    func roomCountsThePicture() async throws {
        let library = try library()
        var spec = TestVideo.Spec(seconds: 4)
        spec.noise = true
        let entry = try await addVideo(to: library, spec)
        let media = entry.bundleURL.appendingPathComponent("audio.mp4")
        let picture = try #require(try await AVURLAsset(url: media).loadTracks(withMediaType: .video).first)
        let pictureRate = try await picture.load(.estimatedDataRate)
        let asked = OSAllocatedUnfairLock<Int64>(initialState: 0)

        await #expect(throws: TrimRefusal.notEnoughRoom) {
            _ = try await library.store.trim(entry.id, removing: [0..<1], hasRoom: { bytes in
                asked.withLock { $0 = bytes }
                return false
            })
        }

        #expect(asked.withLock { $0 } >= Int64(Double(pictureRate) / 8 * 3))
        #expect(!FileManager.default.fileExists(atPath: library.trimFolder.path))
    }

    @Test("a video on a volume that can't clone is refused before anything is read or written; audio there still trims")
    func videoNeedsClones() async throws {
        let library = try library(LibraryStore.TestSeams(copiesBundles: true))
        let video = try await addVideo(to: library)
        let before = try files(video.bundleURL)

        await #expect(throws: TrimRefusal.volumeCannotClone) { _ = try await library.store.trim(video.id, removing: [1..<2]) }

        #expect(try files(video.bundleURL) == before)
        #expect(!FileManager.default.fileExists(atPath: library.trimFolder.path))
        let audio = try await add(to: library)
        _ = try await library.store.trim(audio.id, removing: [2..<4])
    }

    @Test("idle sleep is held off from the render's start until it ends, whether it lands, is refused or is cancelled")
    func holdsOffSleep() async throws {
        let stop = AudioTrim.Stop()
        let stopping = OSAllocatedUnfairLock(initialState: false)
        let library = try library(LibraryStore.TestSeams(trimStep: { step in
            if case .rendering(let fraction) = step, fraction > 0.3, stopping.withLock({ $0 }) { stop.stop() }
        }))
        let landed = Holds()
        let entry = try await addVideo(to: library)
        _ = try await library.store.trim(entry.id, removing: [1..<2], keepAwake: landed.keepAwake)
        #expect(landed.taken == 1 && landed.ended == 1)

        let refused = Holds()
        let damaged = try await addVideo(to: library, damaged: 45)
        await #expect(throws: TrimRefusal.unreadablePicture) {
            _ = try await library.store.trim(damaged.id, removing: [3.5..<4], keepAwake: refused.keepAwake)
        }
        #expect(refused.taken == 1 && refused.ended == 1)

        let cancelled = Holds()
        let other = try await addVideo(to: library)
        stopping.withLock { $0 = true }
        await #expect(throws: CancellationError.self) {
            _ = try await library.store.trim(other.id, removing: [1..<2], stop: stop, keepAwake: cancelled.keepAwake)
        }
        #expect(cancelled.taken == 1 && cancelled.ended == 1)
    }

    @Test("without clones, the trimmed bundle is copied without the media it is about to drop")
    func copyLeavesTheOldMedia() async throws {
        let flushed = OSAllocatedUnfairLock<[String]>(initialState: [])
        let library = try library(LibraryStore.TestSeams(
            copiesBundles: true,
            didFlush: { url in flushed.withLock { $0.append(url.pathComponents.suffix(2).joined(separator: "/")) } }
        ))
        let entry = try await add(to: library)

        _ = try await library.store.trim(entry.id, removing: [2..<4])

        #expect(flushed.withLock { $0 }.filter { $0 == "new.parola/audio.wav" }.count == 1)
    }

    @Test("the checks a trim makes on the files alone run on their own and refuse what no cut could trim, writing nothing")
    func checksUpFront() async throws {
        let library = try library()
        var twoSounds = TestVideo.Spec(seconds: 4)
        twoSounds.secondSoundTrack = true
        let doubled = try await addVideo(to: library, twoSounds)
        var master = TestVideo.Spec(seconds: 4)
        master.codec = .proRes
        let prores = try await addVideo(to: library, master, name: "master.mov")
        let fine = try await addVideo(to: library)

        await #expect(throws: TrimRefusal.severalTracks) { try await library.store.checkTrim(doubled.id) }
        await #expect(throws: TrimRefusal.videoCodec) { try await library.store.checkTrim(prores.id) }
        try await library.store.checkTrim(fine.id)

        #expect(!FileManager.default.fileExists(atPath: library.trimFolder.path))
        #expect(await library.store.listDeleted().isEmpty)
    }
}

extension LibraryStoreTrimTests {
    @Test("a slide held for two minutes: a cut inside it takes its sound and words and nothing the person kept")
    func cutInsideAHeldSlide() async throws {
        let library = try library()
        let spoken = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 1, end: 1.5, text: "uno", words: Self.words(0, [("uno", 1, 1.5)])),
                TranscriptSegment(id: 1, start: 40, end: 41, text: "segreto", words: Self.words(1, [("segreto", 40, 41)])),
                TranscriptSegment(id: 2, start: 100, end: 101, text: "dopo", words: Self.words(2, [("dopo", 100, 101)])),
            ],
            language: "it", modelName: "tiny", durationSeconds: 127
        )
        let slides = TestVideo.Spec.times([0, 600, 1_200, 1_800, 75_000, 75_600], timescale: 600)
        let entry = try await addVideo(to: library, slides, name: "slides.mov", transcript: spoken)

        let outcome = try await library.store.trim(entry.id, removing: [10..<70])

        #expect(abs(outcome.plan.removedSeconds - 60) < 1e-9)
        let loaded = try await library.store.load(entry.id)
        #expect(loaded.document.transcript.segments.map(\.id) == [0, 2])
        #expect(loaded.document.transcript.segments.last?.start == 40)
        let readout = try await TestVideo.read(try #require(loaded.document.audioURL))
        #expect(readout.frames.map(\.number) == [0, 1, 2, 3, 4, 5])
        #expect(readout.frames.map(\.seconds) == [0, 1, 2, 3, 65, 66])
        #expect(readout.storedFrames == 6)
        #expect(readout.clicks.count == 134)
        #expect(abs(readout.soundSeconds - 67) < 0.01)
    }

    @Test("a restore that can't clone a bundle with a picture refuses instead of copying it inside the turn, and changes nothing")
    func restoreWontCopyVideo() async throws {
        let library = try library()
        let entry = try await addVideo(to: library)
        let trim = try await library.store.trim(entry.id, removing: [1..<2])
        let before = try files(entry.bundleURL)
        let copying = LibraryStore(storeAt: library.folder, extraIndexer: nil, seams: LibraryStore.TestSeams(copiesBundles: true))

        await #expect(throws: TrimRefusal.volumeCannotClone) {
            _ = try await copying.restoreReplacedContent(of: entry.id, from: trim.original.id)
        }

        #expect(try files(entry.bundleURL) == before)
        #expect(await copying.listDeleted().map(\.id) == [trim.original.id])
        #expect(library.scratchIsEmpty())
    }
}
