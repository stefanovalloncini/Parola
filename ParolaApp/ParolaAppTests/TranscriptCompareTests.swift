import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

extension TranscriberMockSuites {
    @MainActor
    @Suite("Compare with Previous", .serialized)
    struct TranscriptCompareTests {
        private static let appleSpeech = "apple-speech-analyzer"

        private func makeModel(_ label: String, undo: UndoManager) -> AppModel {
            let model = AppModel(
                skipBootstrap: true,
                defaults: temporaryDefaults(),
                libraryURL: makeTempLibraryURL(label),
                features: Set(ParolaFeature.allCases)
            )
            model.cardMetadataOperation = { _ in nil }
            undo.groupsByEvent = false
            model.undoManager = undo
            return model
        }

        private func makeWAV(_ label: String) throws -> URL {
            let frames = 16_000 * 3 / 10
            var data = Data()
            func ascii(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
            func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            ascii("RIFF"); le32(UInt32(36 + frames * 2)); ascii("WAVE")
            ascii("fmt "); le32(16); le16(1); le16(1); le32(16_000); le32(32_000); le16(2); le16(16)
            ascii("data"); le32(UInt32(frames * 2))
            data.append(Data(count: frames * 2))
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-compare-\(label)-\(UUID().uuidString).wav")
            try data.write(to: url)
            return url
        }

        /// An entry transcribed with Whisper tiny, open, with a favorite and a note on its line.
        private func seed(_ model: AppModel, audio: URL) async throws -> LibraryEntry {
            let entry = try await model.library.add(
                transcript: Transcript(
                    segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "the old take", speaker: "Speaker 1")],
                    language: "en", modelName: "openai_whisper-tiny"
                ),
                audioSource: audio, category: .transcription, title: "Board meeting"
            )
            model.refreshLibrary()
            let listed = await waitUntil(timeoutMs: 10_000) { model.libraryEntry(id: entry.id) != nil }
            #expect(listed)
            model.loadEntry(entry.id)
            let opened = await waitUntil(timeoutMs: 10_000) { model.selectedEntryID == entry.id && model.transcript != nil }
            #expect(opened)
            return try #require(model.libraryEntry(id: entry.id))
        }

        /// Edits the line by hand, then runs the entry again on a mock that hears "the new take".
        private func editAndRunAgain(_ model: AppModel, _ entry: LibraryEntry) async throws {
            model.editSegment(id: 0, newText: "the old take, fixed by hand")
            #expect(await model.flushPendingTranscriptSave())
            await MockTranscriberRegistry.shared.install(engineID: .appleSpeech, response: MockTranscriberResponse(
                segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "the new take")],
                language: "it", modelName: Self.appleSpeech
            ))
            model.retranscribeCurrentEntry(model: Self.appleSpeech, language: "it")
            let landed = await waitUntil(timeoutMs: 10_000) {
                model.retranscribeRequest == nil && model.libraryEntry(id: entry.id)?.previousTranscript != nil
                    && model.transcript?.segments.first?.text == "the new take"
            }
            #expect(landed)
        }

        @Test("Transcribe Again keeps the transcript it replaces, the hand edit in it, with its model, language and date")
        func keepsWhatTranscribeAgainReplaces() async throws {
            try await withMocksCleared(.transcriber) {
                let undo = UndoManager()
                let model = makeModel("compare-kept", undo: undo)
                let wav = try makeWAV("kept")
                defer { try? FileManager.default.removeItem(at: wav) }
                let entry = try await seed(model, audio: wav)

                try await editAndRunAgain(model, entry)

                let stamp = try #require(model.openEntryPreviousTranscript)
                #expect(stamp.modelName == "openai_whisper-tiny")
                #expect(stamp.language == "en")
                #expect(stamp.transcribedAt == entry.createdAt)
                let pair = try #require(await model.transcriptPair())
                #expect(pair.previous.transcript.segments.map(\.text) == ["the old take, fixed by hand"])
                #expect(pair.current.transcript.segments.map(\.text) == ["the new take"])
                #expect(pair.current.modelName == Self.appleSpeech)
                #expect(pair.current.language == "it")
                #expect(pair.current.transcribedAt >= entry.createdAt)
                let diff = TranscriptDiff(previous: pair.previous.transcript, current: pair.current.transcript)
                #expect(diff.changes.map(\.kind) == [.replaced, .removed])
            }
        }

        @Test("keeping the previous transcript brings the hand edit back and lands as Transcribe Again does; Undo puts the new one back with its marks")
        func keepPreviousAndUndo() async throws {
            try await withMocksCleared(.transcriber) {
                let undo = UndoManager()
                let model = makeModel("compare-previous", undo: undo)
                let wav = try makeWAV("previous")
                defer { try? FileManager.default.removeItem(at: wav) }
                let entry = try await seed(model, audio: wav)
                try await editAndRunAgain(model, entry)
                _ = try await model.setSegmentFavorite(0, isFavorite: true)
                try await model.library.setSegmentNote("on the new take", segmentID: 0, for: entry.id)
                await model.refreshLibraryAndWait()

                let kept = await model.keepPreviousTranscript()

                #expect(kept)
                #expect(model.transcript?.segments.map(\.text) == ["the old take, fixed by hand"])
                let stored = try await model.library.load(entry.id)
                #expect(stored.document.transcript.segments.map(\.text) == ["the old take, fixed by hand"])
                #expect(stored.entry.modelName == "openai_whisper-tiny")
                #expect(stored.entry.language == "en")
                #expect(stored.entry.previousTranscript == nil)
                #expect(stored.entry.favoriteSegments.isEmpty)
                #expect(stored.entry.segmentNotes.isEmpty)
                #expect(stored.entry.speakerAssignments.isEmpty)
                #expect(undo.undoActionName == AppModel.keepPreviousActionName())

                undo.undo()
                let undone = await waitUntil(timeoutMs: 10_000) {
                    model.transcript?.segments.first?.text == "the new take" && model.openEntryPreviousTranscript != nil
                }
                #expect(undone)
                let back = try await model.library.load(entry.id)
                #expect(back.document.transcript.segments.map(\.text) == ["the new take"])
                #expect(back.entry.modelName == Self.appleSpeech)
                #expect(back.entry.favoriteSegments == [0])
                #expect(back.entry.segmentNotes == ["0": "on the new take"])
                #expect(try await model.library.previousTranscript(of: entry.id)?.segments.map(\.text) == ["the old take, fixed by hand"])

                #expect(undo.redoActionName == AppModel.keepPreviousActionName())
                undo.redo()
                let redone = await waitUntil(timeoutMs: 10_000) {
                    model.transcript?.segments.first?.text == "the old take, fixed by hand" && model.openEntryPreviousTranscript == nil
                }
                #expect(redone)
                #expect(undo.undoActionName == AppModel.keepPreviousActionName(), "the redo can be undone again")
            }
        }

        @Test("keeping the previous transcript asks first when the newer one has only action items")
        func asksAboutActionItems() async throws {
            try await withMocksCleared(.transcriber) {
                let undo = UndoManager()
                let model = makeModel("compare-action-items", undo: undo)
                let wav = try makeWAV("action-items")
                defer { try? FileManager.default.removeItem(at: wav) }
                let entry = try await seed(model, audio: wav)
                try await editAndRunAgain(model, entry)
                let previous = try #require(await model.transcriptPair()).previous.transcript

                model.transcript?.actionItems = [ActionItem(task: "Send the deck")]

                #expect(model.lossesOfKeepingPrevious(previous) == [.actionItems])
            }
        }

        @Test("keeping the current transcript drops the previous one and changes nothing else; Undo keeps it again")
        func keepCurrentAndUndo() async throws {
            try await withMocksCleared(.transcriber) {
                let undo = UndoManager()
                let model = makeModel("compare-current", undo: undo)
                let wav = try makeWAV("current")
                defer { try? FileManager.default.removeItem(at: wav) }
                let entry = try await seed(model, audio: wav)
                try await editAndRunAgain(model, entry)

                let kept = await model.keepCurrentTranscript()

                #expect(kept)
                #expect(model.openEntryPreviousTranscript == nil)
                #expect(model.transcript?.segments.map(\.text) == ["the new take"])
                #expect(try await model.library.previousTranscript(of: entry.id) == nil)
                #expect(undo.undoActionName == AppModel.keepCurrentActionName())

                undo.undo()
                let undone = await waitUntil(timeoutMs: 10_000) { model.openEntryPreviousTranscript != nil }
                #expect(undone)
                #expect(try await model.library.previousTranscript(of: entry.id)?.segments.map(\.text) == ["the old take, fixed by hand"])
                #expect(model.transcript?.segments.map(\.text) == ["the new take"])
            }
        }

        @Test("the kept transcript goes with its entry, and a dragged copy of the entry leaves it out")
        func removedWithTheEntry() async throws {
            try await withMocksCleared(.transcriber) {
                let undo = UndoManager()
                let model = makeModel("compare-removed", undo: undo)
                let wav = try makeWAV("removed")
                defer { try? FileManager.default.removeItem(at: wav) }
                let entry = try await seed(model, audio: wav)
                try await editAndRunAgain(model, entry)
                let keptFile = entry.bundleURL.appendingPathComponent("previous-transcript.json")
                #expect(FileManager.default.fileExists(atPath: keptFile.path))

                let copy = try LibraryEntryDragItem(id: entry.id, title: "Board meeting", bundleURL: entry.bundleURL).writeCopy()
                defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
                #expect(!FileManager.default.fileExists(atPath: copy.appendingPathComponent("previous-transcript.json").path))
                #expect(try ParolaDocument.read(at: copy).manifest.previousTranscript == nil)

                model.deleteEntry(entry.id)
                let deleted = await waitUntil(timeoutMs: 10_000) { model.libraryEntry(id: entry.id) == nil }
                #expect(deleted)
                #expect(FileManager.default.fileExists(atPath: keptFile.path), "Recently Deleted keeps the bundle whole")
                model.purgeEntry(entry.id)
                let purged = await waitUntil(timeoutMs: 10_000) { !FileManager.default.fileExists(atPath: entry.bundleURL.path) }
                #expect(purged)
            }
        }

        @Test("the comparison opens on the entry's pair, steps through its changes and closes when one is kept")
        func comparisonState() async throws {
            try await withMocksCleared(.transcriber) {
                let undo = UndoManager()
                let model = makeModel("compare-state", undo: undo)
                let wav = try makeWAV("state")
                defer { try? FileManager.default.removeItem(at: wav) }
                let entry = try await seed(model, audio: wav)
                try await editAndRunAgain(model, entry)
                let comparison = TranscriptComparison()

                comparison.open(model)

                let loaded = await waitUntil(timeoutMs: 10_000) { comparison.diff != nil }
                #expect(loaded)
                #expect(comparison.isShowing(entry.id))
                #expect(comparison.changeCount == 2)
                #expect(comparison.excerpts.count == 1)
                #expect(comparison.focusedChange == nil)
                comparison.step(forward: true)
                #expect(comparison.focusedChange == 0)
                #expect(comparison.focusedExcerptID == comparison.excerpts.first?.id)
                comparison.step(forward: true)
                comparison.step(forward: true)
                #expect(comparison.focusedChange == 1)
                #expect(!comparison.canStep(forward: true))
                #expect(comparison.canStep(forward: false))
                comparison.showsAll = true
                #expect(comparison.excerpts.count == 1)

                comparison.keep(.current, model: model)
                let closed = await waitUntil(timeoutMs: 10_000) { !comparison.isShowing(entry.id) }
                #expect(closed)
                #expect(model.openEntryPreviousTranscript == nil)
            }
        }

        @Test("the Transcribe Again alerts say the current transcript is kept, in Italian too")
        func alertsSayItIsKept() throws {
            let ask = RetranscribeAsk(modelName: "m", language: nil, choiceLabel: "Model", substituteModelLabel: nil)
            #expect(ContentSheetsModifier.retranscribeMessage(for: ask).contains(ContentSheetsModifier.keptNote()))
            let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
            let it = try #require(Bundle(path: path))
            #expect(ContentSheetsModifier.keptNote(bundle: it).hasPrefix("La trascrizione attuale viene conservata"))
            #expect(AppModel.keepPreviousActionName(bundle: it) == "Tieni la trascrizione precedente")
            #expect(CompareCopy.changes(3, bundle: it) == "3 modifiche")
        }
    }
}
