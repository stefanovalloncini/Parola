import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

extension TranscriberMockSuites {
    @MainActor
    @Suite("Watched arrivals are never dropped", .serialized)
    struct WatchedArrivalLossTests {

        private static let appleSpeech = "apple-speech-analyzer"

        @MainActor
        private final class HandedBack {
            var urls: [URL] = []
        }

        private func makeModel(library: URL, defaults: UserDefaults) -> AppModel {
            let model = AppModel(
                skipBootstrap: true,
                defaults: defaults,
                libraryURL: library,
                features: Set(ParolaFeature.allCases)
            )
            model.settings.selectedModel = Self.appleSpeech
            model.cardMetadataOperation = { _ in nil }
            model.sweptFolders = { [] }
            return model
        }

        private func makeFolder(_ label: String) throws -> URL {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("parola-loss-\(label)-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }

        private func makeWAV(_ name: String, in folder: URL, seconds: Double = 0.3) throws -> URL {
            let sampleRate = 16_000, channels = 1, bytesPerSample = 2
            let frames = Int(Double(sampleRate) * seconds)
            let dataBytes = frames * channels * bytesPerSample
            var data = Data()
            func ascii(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
            func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            ascii("RIFF"); le32(UInt32(36 + dataBytes)); ascii("WAVE")
            ascii("fmt "); le32(16); le16(1); le16(UInt16(channels))
            le32(UInt32(sampleRate)); le32(UInt32(sampleRate * channels * bytesPerSample))
            le16(UInt16(channels * bytesPerSample)); le16(UInt16(bytesPerSample * 8))
            ascii("data"); le32(UInt32(dataBytes))
            data.append(Data(count: dataBytes))
            let url = folder.appendingPathComponent("\(name).wav")
            try data.write(to: url)
            return url
        }

        private func install(_ gate: MockTranscriberGate, failing: Bool = false) async {
            await MockTranscriberRegistry.shared.install(engineID: .appleSpeech, response: MockTranscriberResponse(
                segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "kept")],
                failure: failing ? MockTranscriberFailure(code: .transcriptionFailed, message: "boom") : nil,
                gate: gate
            ))
        }

        private func arrive(_ model: AppModel, _ urls: [URL]) {
            for url in urls { model.handleWatchedArrival(url) }
        }

        /// An entry of the user's own on screen, so arrivals run out of sight.
        private func openOwnEntry(_ model: AppModel, in folder: URL) async throws -> LibraryEntry {
            let entry = try await model.library.add(
                transcript: Transcript(
                    segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "my own notes")],
                    language: "en", modelName: "stub"
                ),
                audioSource: try makeWAV("own", in: folder, seconds: 1)
            )
            try await model.openEntry(entry.id)
            return entry
        }

        private func savedQueue(_ model: AppModel) throws -> [URL] {
            model.flushWatchedArrivals()
            let data = try Data(contentsOf: model.watchedArrivalsFileURL)
            return try JSONDecoder().decode([WatchedArrival].self, from: data).map(\.url)
        }

        @Test("a burst of changes is written once, later, with the latest queue; a flush writes at once")
        func queueFileIsDebounced() async throws {
            let folder = try makeFolder("debounce")
            defer { try? FileManager.default.removeItem(at: folder) }
            let url = folder.appendingPathComponent("watched-arrivals.json")
            let file = WatchedArrivalsFile(url: url, delay: .milliseconds(80))
            let one = WatchedArrival(url: URL(fileURLWithPath: "/tmp/one.wav"))
            let two = WatchedArrival(url: URL(fileURLWithPath: "/tmp/two.wav"))

            file.save([one])
            file.save([one, two])
            #expect(!FileManager.default.fileExists(atPath: url.path))
            let written = await waitUntil { FileManager.default.fileExists(atPath: url.path) }
            #expect(written)
            let saved = try JSONDecoder().decode([WatchedArrival].self, from: Data(contentsOf: url))
            #expect(saved.map(\.url.lastPathComponent) == ["one.wav", "two.wav"])

            file.save([])
            file.flush()
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }

        @Test("files waiting behind a run when Parola quits come back at the next launch and land")
        func waitingArrivalsSurviveAQuit() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await install(gate)
                let folder = try makeFolder("quit")
                defer { try? FileManager.default.removeItem(at: folder) }
                let library = makeTempLibraryURL("loss-quit")
                let defaults = temporaryDefaults()
                let files = [try makeWAV("One", in: folder), try makeWAV("Two", in: folder, seconds: 0.4)]
                do {
                    let before = makeModel(library: library, defaults: defaults)
                    before.fileTranscribeTask = Task {}
                    arrive(before, files)
                    #expect(try savedQueue(before) == files)
                }

                let after = makeModel(library: library, defaults: defaults)
                #expect(after.watchedArrivals.map(\.url) == files)
                let digests = after.watchedArrivals.compactMap(\.sourceDigest)
                #expect(digests.isEmpty)
                await gate.open()

                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 20_000) { after.watchedLaneIsIdle }
                #expect(watchedLaneIsIdleWait)
                let afterLibraryHasTwo = await waitUntil(timeoutMs: 10_000) { await after.library.list().count == 2 }
                #expect(afterLibraryHasTwo)
                after.flushWatchedArrivals()
                #expect(!FileManager.default.fileExists(atPath: after.watchedArrivalsFileURL.path))
            }
        }

        @Test("files are saved to the line as they are handed over, so a quit during the duplicate check keeps them")
        func arrivalsAreSavedBeforeTheCheck() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await install(gate)
                await gate.open()
                let folder = try makeFolder("quit-checking")
                defer { try? FileManager.default.removeItem(at: folder) }
                let library = makeTempLibraryURL("loss-quit-checking")
                let defaults = temporaryDefaults()
                let files = [
                    try makeWAV("One", in: folder), try makeWAV("Two", in: folder, seconds: 0.4),
                    try makeWAV("Three", in: folder, seconds: 0.5),
                ]
                do {
                    let before = makeModel(library: library, defaults: defaults)
                    arrive(before, files)
                    #expect(before.watchedLaneTask != nil, "the first file's check is under way")
                    #expect(before.backgroundArrivalID == nil && before.visibleArrivalID == nil)
                    #expect(try savedQueue(before) == files)
                    before.preemptWatchedLane()
                }

                let after = makeModel(library: library, defaults: defaults)
                #expect(after.watchedArrivals.map(\.url) == files)
                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 20_000) { after.watchedLaneIsIdle }
                #expect(watchedLaneIsIdleWait)
                let afterLibraryHasThree = await waitUntil(timeoutMs: 10_000) { await after.library.list().count == 3 }
                #expect(afterLibraryHasThree)
            }
        }

        @Test("a file the library already holds is skipped by the check before its run, even after a quit")
        func duplicateIsSkippedBeforeItsRun() async throws {
            let folder = try makeFolder("duplicate")
            defer { try? FileManager.default.removeItem(at: folder) }
            let model = makeModel(library: makeTempLibraryURL("loss-duplicate"), defaults: temporaryDefaults())
            let file = try makeWAV("Known", in: folder)
            _ = try await model.library.add(
                transcript: Transcript(
                    segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "already here")],
                    language: "en", modelName: "stub"
                ),
                audioSource: file
            )
            model.watchedArrivals = [WatchedArrival(url: file)]

            model.pumpWatchedLane()

            let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 10_000) { model.watchedLaneIsIdle }
            #expect(watchedLaneIsIdleWait)
            #expect(model.batchDuplicatesSkipped == 1)
            #expect(model.fileTranscribeTask == nil)
            #expect(await model.library.list().count == 1)
        }

        @Test("a file running out of sight when Parola quits comes back at the next launch")
        func runningArrivalSurvivesAQuit() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await install(gate)
                let folder = try makeFolder("quit-running")
                defer { try? FileManager.default.removeItem(at: folder) }
                let library = makeTempLibraryURL("loss-quit-running")
                let defaults = temporaryDefaults()
                let file = try makeWAV("Running", in: folder)
                do {
                    let before = makeModel(library: library, defaults: defaults)
                    _ = try await openOwnEntry(before, in: folder)
                    arrive(before, [file])
                    let backgroundArrivalIDWait = await waitUntil { before.backgroundArrivalID != nil }
                    #expect(backgroundArrivalIDWait)
                    #expect(try savedQueue(before) == [file])
                    before.preemptWatchedLane()
                }

                let after = makeModel(library: library, defaults: defaults)
                #expect(after.watchedArrivals.map(\.url) == [file])
                await gate.open()
                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 20_000) { after.watchedLaneIsIdle }
                #expect(watchedLaneIsIdleWait)
                let titles = await after.library.list().map(LibraryEntryDisplay.title(for:))
                #expect(titles.contains("Running"))
            }
        }

        @Test("a landing that has begun is on disk before its entry starts saving, and a new arrival before anything else")
        func landingAndArrivalReachTheDiskAtOnce() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await install(gate)
                await gate.open()
                let folder = try makeFolder("urgent")
                defer { try? FileManager.default.removeItem(at: folder) }
                let model = makeModel(library: makeTempLibraryURL("urgent"), defaults: temporaryDefaults())
                let queueFile = model.watchedArrivalsFileURL
                model.watchedArrivalsFile = WatchedArrivalsFile(url: queueFile, delay: .seconds(3600))
                let seen = OSAllocatedUnfairLock<Bool?>(initialState: nil)
                let queueIsLanding: @Sendable () -> Bool = {
                    guard let data = try? Data(contentsOf: queueFile),
                          let saved = try? JSONDecoder().decode([WatchedArrival].self, from: data)
                    else { return false }
                    return saved.first?.isLanding == true
                }
                model.beforeLandingSave = {
                    for _ in 0..<3_000 where !queueIsLanding() {
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    seen.withLock { $0 = queueIsLanding() }
                    throw CancellationError()
                }
                _ = try await openOwnEntry(model, in: folder)
                let file = try makeWAV("Urgent", in: folder)
                arrive(model, [file])
                let arrivedOnDisk = await waitUntil {
                    (try? Data(contentsOf: queueFile)).flatMap { try? JSONDecoder().decode([WatchedArrival].self, from: $0) }?.isEmpty == false
                }
                #expect(arrivedOnDisk, "the hour the debounce would have kept")
                let reported = await waitUntil(timeoutMs: 40_000) { seen.withLock { $0 } != nil }
                #expect(reported)
                let landedBeforeSave = seen.withLock { $0 }
                #expect(landedBeforeSave == true)
            }
        }

        @Test("a file whose entry is still being saved when Parola quits runs again at the next launch")
        func landingArrivalSurvivesAQuit() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await install(gate)
                await gate.open()
                let folder = try makeFolder("quit-landing")
                defer { try? FileManager.default.removeItem(at: folder) }
                let library = makeTempLibraryURL("loss-quit-landing")
                let defaults = temporaryDefaults()
                let file = try makeWAV("Copying", in: folder)
                let (held, release) = AsyncStream<Void>.makeStream()
                defer { release.finish() }
                do {
                    let before = makeModel(library: library, defaults: defaults)
                    before.beforeLandingSave = {
                        for await _ in held {}
                        throw CancellationError()
                    }
                    _ = try await openOwnEntry(before, in: folder)
                    arrive(before, [file])
                    let firstArrivalIsLanding = await waitUntil(timeoutMs: 10_000) { before.watchedArrivals.first?.isLanding == true }
                    #expect(firstArrivalIsLanding)
                    #expect(try savedQueue(before) == [file])
                }

                let after = makeModel(library: library, defaults: defaults)
                #expect(after.watchedArrivals.map(\.url) == [file])
                #expect(after.watchedArrivals.first?.isLanding == false)
                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 20_000) { after.watchedLaneIsIdle }
                #expect(watchedLaneIsIdleWait)
                let titles = await after.library.list().map(LibraryEntryDisplay.title(for:))
                #expect(titles.contains("Copying"))
            }
        }

        @Test("a save a quit cut short that finished anyway isn't transcribed again, even under Transcribe it again",
              arguments: [true, false])
        func interruptedSaveIsNotRunTwice(interrupted: Bool) async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await install(gate)
                await gate.open()
                let folder = try makeFolder("interrupted-\(interrupted)")
                defer { try? FileManager.default.removeItem(at: folder) }
                let library = makeTempLibraryURL("loss-interrupted")
                let defaults = temporaryDefaults()
                defaults.set(DuplicateImportPolicy.transcribeAgain.rawValue, forKey: "duplicateImportPolicy")
                let file = try makeWAV("Saved", in: folder)
                do {
                    let before = makeModel(library: library, defaults: defaults)
                    _ = try await before.library.add(
                        transcript: Transcript(
                            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "kept")],
                            language: "en", modelName: "stub"
                        ),
                        audioSource: file
                    )
                    var saved = WatchedArrival(url: file)
                    saved.isLanding = interrupted
                    before.watchedArrivals = [saved]
                    before.flushWatchedArrivals()
                }

                let after = makeModel(library: library, defaults: defaults)
                #expect(after.watchedArrivals.first?.landingInterrupted == interrupted)
                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 20_000) { after.watchedLaneIsIdle }
                #expect(watchedLaneIsIdleWait)

                let count = await after.library.list().count
                #expect(count == (interrupted ? 1 : 2))
                #expect(after.batchDuplicatesSkipped == 0)
            }
        }

        @Test("a copy of a file offered again while its entry is saved waits for the save, then the check drops it")
        func reofferWaitsForTheSave() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await install(gate)
                await gate.open()
                let folder = try makeFolder("reoffer-saving")
                defer { try? FileManager.default.removeItem(at: folder) }
                let model = makeModel(library: makeTempLibraryURL("loss-reoffer-saving"), defaults: temporaryDefaults())
                let own = try await openOwnEntry(model, in: folder)
                let (held, release) = AsyncStream<Void>.makeStream()
                defer { release.finish() }
                model.beforeLandingSave = {
                    for await _ in held { break }
                }
                let file = try makeWAV("Saving", in: folder)
                arrive(model, [file])
                let firstArrivalIsLanding = await waitUntil(timeoutMs: 10_000) { model.watchedArrivals.first?.isLanding == true }
                #expect(firstArrivalIsLanding)

                arrive(model, [file])
                await settle()
                #expect(model.watchedArrivals.map(\.url) == [file, file])
                #expect(model.watchedLaneTask == nil)
                #expect(model.backgroundArrivalID == nil)

                release.yield()

                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 20_000) { model.watchedLaneIsIdle }
                #expect(watchedLaneIsIdleWait)
                let saved = await model.library.list().filter { $0.id != own.id }
                #expect(saved.map(LibraryEntryDisplay.title(for:)) == ["Saving"])
                #expect(model.batchDuplicatesSkipped == 1)
            }
        }

        @Test("a file whose entry couldn't be saved keeps its place and stops the lane until Retry", arguments: [false, true])
        func failedSaveHoldsTheLine(outOfSight: Bool) async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await install(gate)
                await gate.open()
                let folder = try makeFolder("save-failed-\(outOfSight)")
                defer { try? FileManager.default.removeItem(at: folder) }
                let model = makeModel(library: makeTempLibraryURL("loss-save-failed"), defaults: temporaryDefaults())
                let handedBack = HandedBack()
                model.offerWatchedFileAgain = { handedBack.urls.append($0) }
                let own = outOfSight ? try await openOwnEntry(model, in: folder) : nil
                model.beforeLandingSave = { throw CocoaError(.fileWriteOutOfSpace) }
                let file = try makeWAV("Unsaved", in: folder)

                arrive(model, [file])

                let watchedLanePausedAtWait = await waitUntil(timeoutMs: 10_000) { model.watchedLanePausedAt != nil }
                #expect(watchedLanePausedAtWait)
                #expect(handedBack.urls.isEmpty)
                #expect(model.watchedArrivals.map(\.url) == [file])
                #expect(model.watchedArrivals.first?.isLanding == false)
                #expect(try savedQueue(model) == [file])
                #expect(model.nonFatalWarning?.contains("couldn't save it to your library") == true)
                if outOfSight {
                    guard case .unsaved = model.arrivalNotice?.state else {
                        Issue.record("expected the toast to say the save failed")
                        return
                    }
                }

                model.beforeLandingSave = nil
                model.resumeWatchedLane()

                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 20_000) { model.watchedLaneIsIdle }
                #expect(watchedLaneIsIdleWait)
                let saved = await model.library.list().filter { $0.id != own?.id }
                #expect(saved.map(LibraryEntryDisplay.title(for:)) == ["Unsaved"])
            }
        }

        @Test("Retry after a failed save saves the transcript it kept instead of transcribing again", arguments: [true, false])
        func retrySavesWhatItKept(outOfSight: Bool) async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await install(gate)
                await gate.open()
                let folder = try makeFolder("resave-\(outOfSight)")
                defer { try? FileManager.default.removeItem(at: folder) }
                let model = makeModel(library: makeTempLibraryURL("loss-resave"), defaults: temporaryDefaults())
                let runs = Calls()
                model.postProcessOperation = { transcript in
                    _ = await runs.next()
                    return transcript
                }
                let own = outOfSight ? try await openOwnEntry(model, in: folder) : nil
                model.beforeLandingSave = { throw CocoaError(.fileWriteOutOfSpace) }
                let file = try makeWAV("Kept", in: folder)
                arrive(model, [file])
                let watchedLanePausedAtWait = await waitUntil(timeoutMs: 10_000) { model.watchedLanePausedAt != nil }
                #expect(watchedLanePausedAtWait)
                #expect(model.unsavedLandings.count == 1)
                if !outOfSight {
                    #expect(model.selectedEntryID == nil)
                    #expect(model.transcript?.segments.first?.text == "kept")
                    model.transcript?.segments[0].text = "edited while unsaved"
                }

                model.beforeLandingSave = nil
                model.resumeWatchedLane()

                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 20_000) { model.watchedLaneIsIdle }
                #expect(watchedLaneIsIdleWait)
                #expect(await runs.count == 1, "the file was transcribed once")
                let saved = await model.library.list().filter { $0.id != own?.id }
                #expect(saved.count == 1)
                let entry = try #require(saved.first)
                if outOfSight {
                    #expect(model.selectedEntryID == own?.id)
                    #expect(model.arrivalNotice?.state == .saved(entry.id))
                } else {
                    let selectedEntryIDWait = await waitUntil { model.selectedEntryID == entry.id }
                    #expect(selectedEntryIDWait, "the pane is the saved entry now")
                    let stored = try await model.library.load(entry.id).document.transcript
                    #expect(stored.segments.first?.text == "edited while unsaved")
                }
            }
        }

        @Test("a run that stalls on the file or finds it missing waits for the folder, as the check before it would")
        func unreadableDuringTheRunWaits() async throws {
            let folder = try makeFolder("read-stall")
            defer { try? FileManager.default.removeItem(at: folder) }
            let model = makeModel(library: makeTempLibraryURL("loss-read-stall"), defaults: temporaryDefaults())
            let handedBack = HandedBack()
            model.offerWatchedFileAgain = { handedBack.urls.append($0) }
            let stalled = WatchedArrival(url: folder.appendingPathComponent("stalled.wav"))
            let missing = WatchedArrival(url: folder.appendingPathComponent("missing.wav"))
            model.fileTranscribeTask = Task {}
            model.watchedArrivals = [stalled, missing]

            model.failArrival(stalled, error: ParolaError.fileReadTimedOut(name: "stalled.wav"))
            model.failArrival(missing, error: ParolaError.fileMissing(missing.url))

            #expect(model.watchedArrivals.map(\.id) == [stalled.id, missing.id])
            #expect(model.unreachableArrivalIDs == [stalled.id, missing.id])
            #expect(handedBack.urls.isEmpty)
            model.watchedArrivals = []
            model.fileTranscribeTask = nil
        }

        @Test("a file whose run ends the helper goes behind the others, and a second run in a row to end it stops the line with both in it")
        func helperStopKeepsTheLine() async throws {
            let folder = try makeFolder("helper-stop")
            defer { try? FileManager.default.removeItem(at: folder) }
            let model = makeModel(library: makeTempLibraryURL("loss-helper-stop"), defaults: temporaryDefaults())
            let handedBack = HandedBack()
            model.offerWatchedFileAgain = { handedBack.urls.append($0) }
            let first = WatchedArrival(url: folder.appendingPathComponent("first.wav"))
            let second = WatchedArrival(url: folder.appendingPathComponent("second.wav"))
            model.fileTranscribeTask = Task {}
            model.watchedArrivals = [first, second]

            model.failArrival(first, error: EngineHelperError.transcriptionStopped)
            #expect(model.watchedArrivals.map(\.id) == [second.id, first.id])
            #expect(model.watchedLanePausedAt == nil)

            model.failArrival(second, error: EngineHelperError.transcriptionStopped)
            #expect(model.watchedArrivals.map(\.id) == [second.id, first.id])
            #expect(model.watchedLanePausedAt != nil)
            #expect(handedBack.urls.isEmpty)
            model.watchedArrivals = []
            model.fileTranscribeTask = nil
        }

        @Test("a file that ends the helper twice with no other in line stops it, and the next to arrive goes first")
        func loneHelperStopLetsTheNextFileThrough() async throws {
            let folder = try makeFolder("helper-stop-alone")
            defer { try? FileManager.default.removeItem(at: folder) }
            let model = makeModel(library: makeTempLibraryURL("loss-helper-stop-alone"), defaults: temporaryDefaults())
            let bad = WatchedArrival(url: folder.appendingPathComponent("bad.wav"))
            let good = WatchedArrival(url: folder.appendingPathComponent("good.wav"))
            model.fileTranscribeTask = Task {}
            model.watchedArrivals = [bad]

            model.failArrival(bad, error: EngineHelperError.transcriptionStopped)
            #expect(model.watchedLanePausedAt == nil)
            model.failArrival(bad, error: EngineHelperError.transcriptionStopped)
            #expect(model.watchedLanePausedAt != nil)

            model.enqueueWatchedArrival(good)
            #expect(model.watchedArrivals.map(\.id) == [good.id, bad.id])
            #expect(model.watchedLanePausedAt == nil)
            model.watchedArrivals = []
            model.fileTranscribeTask = nil
        }

        @Test("which failures wait for the folder: a stalled read and a missing file, not a file that won't decode")
        func whatWaitsForTheFolder() {
            let url = URL(fileURLWithPath: "/Volumes/Share/memo.wav")
            #expect(AppModel.waitsForItsFolder(ParolaError.fileMissing(url)))
            #expect(AppModel.waitsForItsFolder(ParolaError.fileReadTimedOut(name: "memo.wav")))
            #expect(!AppModel.waitsForItsFolder(ParolaError.audioLoadFailed(url, underlying: "not audio")))
            #expect(!AppModel.waitsForItsFolder(ParolaError.transcriptionFailed("WhisperKit returned no results")))
        }

        @Test("Cancel stops the file in the window for good, hands it back, and lets the rest finish out of sight")
        func cancelStopsTheWindowRunOnly() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await install(gate)
                let folder = try makeFolder("cancel")
                defer { try? FileManager.default.removeItem(at: folder) }
                let model = makeModel(library: makeTempLibraryURL("loss-cancel"), defaults: temporaryDefaults())
                let handedBack = HandedBack()
                model.offerWatchedFileAgain = { handedBack.urls.append($0) }
                let files = [try makeWAV("First", in: folder), try makeWAV("Second", in: folder, seconds: 0.4)]
                arrive(model, files)
                let visibleArrivalIDWait = await waitUntil { model.visibleArrivalID != nil }
                #expect(visibleArrivalIDWait)
                #expect(model.fileTranscribeTask != nil)

                model.cancelCurrentWork()

                #expect(model.visibleArrivalID == nil)
                #expect(handedBack.urls == [files[0]])
                #expect(model.watchedArrivals.map(\.url) == [files[1]])
                #expect(model.watchedArrivals.first?.inBackground == true)
                await gate.open()
                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 20_000) { model.watchedLaneIsIdle }
                #expect(watchedLaneIsIdleWait)
                let titles = await model.library.list().map(LibraryEntryDisplay.title(for:))
                #expect(titles == ["Second"])
                #expect(model.transcript == nil)
                #expect(model.phase == .idle)
                #expect(model.arrivalNotice?.name == "Second")
            }
        }

        @Test("Stop on the running strip stops the file out of sight, hands it back, and the next one runs")
        func stopEndsTheBackgroundRun() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await install(gate)
                let folder = try makeFolder("stop")
                defer { try? FileManager.default.removeItem(at: folder) }
                let model = makeModel(library: makeTempLibraryURL("loss-stop"), defaults: temporaryDefaults())
                let handedBack = HandedBack()
                model.offerWatchedFileAgain = { handedBack.urls.append($0) }
                let own = try await openOwnEntry(model, in: folder)
                let files = [try makeWAV("Long", in: folder), try makeWAV("Short", in: folder, seconds: 0.4)]
                arrive(model, files)
                let backgroundArrivalIDWait = await waitUntil(timeoutMs: 10_000) { model.backgroundArrivalID != nil }
                #expect(backgroundArrivalIDWait)
                #expect(model.runningArrivalNotice?.name == "Long")
                #expect(model.runningArrivalNotice?.state == .running)

                model.stopBackgroundArrival()

                #expect(handedBack.urls == [files[0]])
                #expect(model.watchedArrivals.map(\.url) == [files[1]])
                await gate.open()
                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 20_000) { model.watchedLaneIsIdle }
                #expect(watchedLaneIsIdleWait)
                let titles = await model.library.list().filter { $0.id != own.id }.map(LibraryEntryDisplay.title(for:))
                #expect(titles == ["Short"])
                #expect(model.runningArrivalNotice == nil)
                #expect(model.selectedEntryID == own.id)
            }
        }

        @Test("a file the user opens takes the window from an arrival, which goes back to the head of the line")
        func userRunPreemptsTheVisibleArrival() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await install(gate)
                let folder = try makeFolder("preempt-visible")
                defer { try? FileManager.default.removeItem(at: folder) }
                let model = makeModel(library: makeTempLibraryURL("loss-preempt"), defaults: temporaryDefaults())
                let arrived = try makeWAV("Arrived", in: folder)
                let later = try makeWAV("Later", in: folder, seconds: 0.5)
                let opened = try makeWAV("Opened", in: folder, seconds: 0.6)
                arrive(model, [arrived])
                let visibleArrivalIDWait = await waitUntil { model.visibleArrivalID != nil }
                #expect(visibleArrivalIDWait)
                arrive(model, [later])

                model.transcribe(fileURL: opened)
                let sourceFileURLWait = await waitUntil(timeoutMs: 10_000) { model.sourceFileURL == opened }
                #expect(sourceFileURLWait)

                #expect(model.visibleArrivalID == nil)
                #expect(model.watchedArrivals.map(\.url) == [arrived, later])
                #expect(model.watchedArrivals.first?.inBackground == true)
                await gate.open()
                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 20_000) { model.watchedLaneIsIdle && model.fileTranscribeTask == nil }
                #expect(watchedLaneIsIdleWait)
                let libraryHasThree = await waitUntil(timeoutMs: 10_000) { await model.library.list().count == 3 }
                #expect(libraryHasThree)
                #expect(model.transcript?.segments.first?.text == "kept")
                #expect(model.sourceFileURL == opened)
            }
        }

        private actor Calls {
            var count = 0
            func next() -> Int {
                count += 1
                return count
            }
        }

        @Test("a run in the window replaced while it post-processes lands once, out of sight, not twice")
        func replacedDuringPostProcessingLandsOnce() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await install(gate)
                await gate.open()
                let folder = try makeFolder("postprocess")
                defer { try? FileManager.default.removeItem(at: folder) }
                let model = makeModel(library: makeTempLibraryURL("loss-postprocess"), defaults: temporaryDefaults())
                let calls = Calls()
                let (held, release) = AsyncStream<Void>.makeStream()
                defer { release.finish() }
                model.postProcessOperation = { transcript in
                    if await calls.next() == 1 {
                        for await _ in held { break }
                    }
                    return transcript
                }
                let arrived = try makeWAV("Arrived", in: folder)
                let opened = try makeWAV("Opened", in: folder, seconds: 0.6)
                arrive(model, [arrived])
                let oneCallMade = await waitUntil(timeoutMs: 10_000) { await calls.count == 1 }
                #expect(oneCallMade)

                model.transcribe(fileURL: opened)
                let sourceFileURLWait = await waitUntil(timeoutMs: 10_000) { model.sourceFileURL == opened }
                #expect(sourceFileURLWait)
                release.yield()

                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 20_000) { model.watchedLaneIsIdle && model.fileTranscribeTask == nil }
                #expect(watchedLaneIsIdleWait)
                await model.awaitLandingSteps()
                await waitUntil { await model.library.list().count == 2 }
                let titles = await model.library.list().map(LibraryEntryDisplay.title(for:)).sorted()
                #expect(titles == ["Arrived", "Opened"])
                #expect(model.sourceFileURL?.lastPathComponent == "Opened.wav")
            }
        }

        @Test("a file whose folder is missing keeps its place, lets the rest go, and runs when the folder is back")
        func unreachableFolderKeepsItsFiles() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await install(gate)
                await gate.open()
                let root = try makeFolder("unreachable")
                defer { try? FileManager.default.removeItem(at: root) }
                let share = root.appendingPathComponent("Share", isDirectory: true)
                let local = root.appendingPathComponent("Local", isDirectory: true)
                let away = root.appendingPathComponent("Unmounted", isDirectory: true)
                for folder in [share, local] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
                let model = makeModel(library: makeTempLibraryURL("loss-unreachable"), defaults: temporaryDefaults())
                _ = try await openOwnEntry(model, in: root)
                let onShare = try makeWAV("On the share", in: share)
                let onDisk = try makeWAV("On the disk", in: local, seconds: 0.5)
                model.fileTranscribeTask = Task {}
                arrive(model, [onShare, onDisk])
                try FileManager.default.moveItem(at: share, to: away)

                model.fileTranscribeTask = nil

                let watchedArrivalsMatchOnShare = await waitUntil(timeoutMs: 20_000) { model.watchedArrivals.map(\.url) == [onShare] }
                #expect(watchedArrivalsMatchOnShare)
                #expect(model.watchedLaneTask == nil)
                #expect(model.unreachableArrivalIDs == Set(model.watchedArrivals.map(\.id)))
                #expect(await model.library.list().map(LibraryEntryDisplay.title(for:)).contains("On the disk"))

                try FileManager.default.moveItem(at: away, to: share)
                model.retryUnreachableArrivals()

                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 20_000) { model.watchedLaneIsIdle }
                #expect(watchedLaneIsIdleWait)
                #expect(await model.library.list().map(LibraryEntryDisplay.title(for:)).contains("On the share"))
            }
        }

        @Test("a folder that doesn't answer before the deadline keeps its file waiting")
        func stalledFolderKeepsItsFile() async throws {
            let folder = try makeFolder("stalled")
            defer { try? FileManager.default.removeItem(at: folder) }
            let bootstrap = AppBootstrap(
                mode: .test,
                library: makeTempLibraryURL("loss-stalled"),
                defaultsOverride: temporaryDefaults(),
                sideEffects: [],
                filePicker: TestFilePicker(),
                clock: ContinuousClock(),
                fileReadDeadline: .milliseconds(200)
            )
            let model = AppModel(bootstrap: bootstrap)
            let stall = DispatchSemaphore(value: 0)
            defer { stall.signal() }
            model.watchedFileReach = { _, _ in
                stall.wait()
                return .gone
            }
            let file = try makeWAV("Stalled", in: folder)

            arrive(model, [file])

            let hasUnreachableArrivals = await waitUntil(timeoutMs: 5_000) { !model.unreachableArrivalIDs.isEmpty }
            #expect(hasUnreachableArrivals)
            #expect(model.watchedArrivals.map(\.url) == [file])
            #expect(model.watchedLaneTask == nil)
            #expect(model.fileTranscribeTask == nil)
            model.watchedArrivals = []
        }

        private func installChecksumFailure() async {
            await MockTranscriberRegistry.shared.install(engineID: .appleSpeech, response: MockTranscriberResponse(
                failure: MockTranscriberFailure(code: .modelChecksumMismatch, message: "weights")
            ))
        }

        @Test("a model failure stops the lane with every file still waiting, and Retry lands them all")
        func modelFailurePausesTheLane() async throws {
            try await withMocksCleared(.transcriber) {
                await installChecksumFailure()
                let folder = try makeFolder("paused")
                defer { try? FileManager.default.removeItem(at: folder) }
                let model = makeModel(library: makeTempLibraryURL("loss-paused"), defaults: temporaryDefaults())
                let handedBack = HandedBack()
                model.offerWatchedFileAgain = { handedBack.urls.append($0) }
                let own = try await openOwnEntry(model, in: folder)
                let files = [try makeWAV("First", in: folder), try makeWAV("Second", in: folder, seconds: 0.4)]

                arrive(model, files)

                let watchedLanePausedAtWait = await waitUntil(timeoutMs: 10_000) { model.watchedLanePausedAt != nil }
                #expect(watchedLanePausedAtWait)
                await settle()
                #expect(model.watchedArrivals.map(\.url) == files)
                #expect(model.watchedLaneTask == nil)
                #expect(handedBack.urls.isEmpty)
                guard case .paused = model.arrivalNotice?.state else {
                    Issue.record("expected the lane to say it stopped")
                    return
                }
                #expect(model.arrivalNotice?.name == "First")

                let gate = MockTranscriberGate()
                await install(gate)
                await gate.open()
                // The session keeps the engine it loaded; dropping it picks up the working mock.
                await model.unloadTranscriptionSession()
                model.resumeWatchedLane()

                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 20_000) { model.watchedLaneIsIdle }
                #expect(watchedLaneIsIdleWait)
                let titles = await model.library.list().filter { $0.id != own.id }.map(LibraryEntryDisplay.title(for:))
                #expect(Set(titles) == ["First", "Second"])
            }
        }

        @Test("a stopped lane starts again once a later foreground run lets go, not on the let-go of the run that failed")
        func pausedLaneResumesOnTheNextLetGo() async throws {
            try await withMocksCleared(.transcriber) {
                await installChecksumFailure()
                let folder = try makeFolder("paused-letgo")
                defer { try? FileManager.default.removeItem(at: folder) }
                let model = makeModel(library: makeTempLibraryURL("loss-paused-letgo"), defaults: temporaryDefaults())
                let file = try makeWAV("Waiting", in: folder)

                arrive(model, [file])

                let watchedLanePausedAtWait = await waitUntil(timeoutMs: 10_000) { model.watchedLanePausedAt != nil }
                #expect(watchedLanePausedAtWait)
                await model.awaitArrivalDrain()
                #expect(model.watchedLanePausedAt != nil, "the failing run's own let-go leaves the lane stopped")
                #expect(model.watchedArrivals.map(\.url) == [file])
                #expect(model.failedFileURL == file)

                let gate = MockTranscriberGate()
                await install(gate)
                await gate.open()
                await model.unloadTranscriptionSession()
                model.fileTranscribeTask = Task {}
                model.fileTranscribeTask = nil
                await model.awaitArrivalDrain()

                #expect(model.watchedLanePausedAt == nil)
                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 20_000) { model.watchedLaneIsIdle }
                #expect(watchedLaneIsIdleWait)
                #expect(await model.library.list().count == 1)
            }
        }

        @Test("Retry on the error pane of a watched file that stopped the lane starts the lane, not a second copy")
        func errorPaneRetryResumesTheLane() async throws {
            try await withMocksCleared(.transcriber) {
                await installChecksumFailure()
                let folder = try makeFolder("paused-retry")
                defer { try? FileManager.default.removeItem(at: folder) }
                let model = makeModel(library: makeTempLibraryURL("loss-paused-retry"), defaults: temporaryDefaults())
                let file = try makeWAV("Retried", in: folder)
                arrive(model, [file])
                let watchedLanePausedAtWait = await waitUntil(timeoutMs: 10_000) {
                    model.watchedLanePausedAt != nil && model.canRetryFailedTranscription
                }
                #expect(watchedLanePausedAtWait)

                let gate = MockTranscriberGate()
                await install(gate)
                await gate.open()
                await model.unloadTranscriptionSession()
                model.retryFailedTranscription()

                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 20_000) { model.watchedLaneIsIdle }
                #expect(watchedLaneIsIdleWait)
                #expect(await model.library.list().count == 1)
                #expect(!model.settings.recentFiles.contains(file))
            }
        }

        @Test("a speaker model that can't load stops the lane with both files waiting; a file that won't decode leaves alone")
        func engineLoadFailurePausesDecodeFailureDrops() async throws {
            try await withMocksCleared(.transcriber) {
                await MockTranscriberRegistry.shared.install(engineID: .appleSpeech, response: MockTranscriberResponse(
                    failure: MockTranscriberFailure(code: .engineLoadFailed, message: "SpeakerKit init failed: offline")
                ))
                let folder = try makeFolder("engine-load")
                defer { try? FileManager.default.removeItem(at: folder) }
                let model = makeModel(library: makeTempLibraryURL("loss-engine-load"), defaults: temporaryDefaults())
                let handedBack = HandedBack()
                model.offerWatchedFileAgain = { handedBack.urls.append($0) }
                _ = try await openOwnEntry(model, in: folder)
                let files = [try makeWAV("First", in: folder), try makeWAV("Second", in: folder, seconds: 0.4)]

                arrive(model, files)

                let watchedLanePausedAtWait = await waitUntil(timeoutMs: 10_000) { model.watchedLanePausedAt != nil }
                #expect(watchedLanePausedAtWait)
                #expect(model.watchedArrivals.map(\.url) == files)
                #expect(handedBack.urls.isEmpty)

                await MockTranscriberRegistry.shared.install(engineID: .appleSpeech, response: MockTranscriberResponse(
                    failure: MockTranscriberFailure(code: .transcriptionFailed, message: "not audio")
                ))
                await model.unloadTranscriptionSession()
                model.resumeWatchedLane()

                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 10_000) { model.watchedLaneIsIdle }
                #expect(watchedLaneIsIdleWait)
                #expect(handedBack.urls == files)
            }
        }

        @Test("what stops the lane: engine, model and network failures, never a file's own")
        func whatStopsTheLane() {
            #expect(AppModel.stopsWatchedLane(ParolaError.engineLoadFailed("model load failed")))
            #expect(AppModel.stopsWatchedLane(ParolaError.modelDownloadFailed("m", underlying: "offline")))
            #expect(AppModel.stopsWatchedLane(URLError(.notConnectedToInternet)))
            #expect(AppModel.stopsWatchedLane(ParolaError.ioError(FixedFailureText.audioCopyNotWritten)))
            #expect(!AppModel.stopsWatchedLane(ParolaError.transcriptionFailed("WhisperKit returned no results")))
            #expect(!AppModel.stopsWatchedLane(ParolaError.unreadableFile(name: "a.wav", reason: nil)))
        }

        @Test("a settings reset leaves the files waiting in the line")
        func settingsResetKeepsTheLine() async throws {
            let folder = try makeFolder("reset")
            defer { try? FileManager.default.removeItem(at: folder) }
            let model = makeModel(library: makeTempLibraryURL("loss-reset"), defaults: temporaryDefaults())
            model.fileTranscribeTask = Task {}
            let file = try makeWAV("Waiting", in: folder)
            arrive(model, [file])

            model.reloadSettings()

            #expect(model.watchedArrivals.map(\.url) == [file])
            #expect(try savedQueue(model) == [file])
            model.watchedArrivals = []
            model.fileTranscribeTask = nil
        }

        @Test("a file that fails, in the window or out of sight, is handed back to its watcher", arguments: [false, true])
        func failedArrivalIsHandedBack(outOfSight: Bool) async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await install(gate, failing: true)
                await gate.open()
                let folder = try makeFolder("failed-\(outOfSight)")
                defer { try? FileManager.default.removeItem(at: folder) }
                let model = makeModel(library: makeTempLibraryURL("loss-failed"), defaults: temporaryDefaults())
                let handedBack = HandedBack()
                model.offerWatchedFileAgain = { handedBack.urls.append($0) }
                if outOfSight { _ = try await openOwnEntry(model, in: folder) }
                let file = try makeWAV("Broken", in: folder)

                arrive(model, [file])

                let watchedLaneIsIdleWait = await waitUntil(timeoutMs: 10_000) { model.watchedLaneIsIdle }
                #expect(watchedLaneIsIdleWait)
                #expect(handedBack.urls == [file])
                if outOfSight {
                    #expect(model.arrivalNotice?.name == "Broken")
                } else {
                    #expect(model.failedFileURL == file)
                }
            }
        }
    }
}
