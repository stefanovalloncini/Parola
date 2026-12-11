import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// Holds every translator call until it opens, and lets a test wait for the first call to arrive.
private actor TranslatorGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var arrivals: [CheckedContinuation<Void, Never>] = []
    private(set) var calls = 0

    func pass() async {
        calls += 1
        for arrival in arrivals { arrival.resume() }
        arrivals = []
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func firstCall() async {
        guard calls == 0 else { return }
        await withCheckedContinuation { arrivals.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

private struct GatedTranslator: TranscriptTranslating {
    let gate: TranslatorGate
    var providerName: String { "mock" }

    func translate(_ texts: [(id: Int, text: String)], from source: String?, to target: String) async throws -> [Int: String] {
        await gate.pass()
        return Dictionary(uniqueKeysWithValues: texts.map { ($0.id, "[\(target)] \($0.text)") })
    }
}

private struct DroppingTranslator: TranscriptTranslating {
    let dropping: Set<Int>
    var providerName: String { "mock" }

    func translate(_ texts: [(id: Int, text: String)], from source: String?, to target: String) async throws -> [Int: String] {
        Dictionary(uniqueKeysWithValues: texts.filter { !dropping.contains($0.id) }.map { ($0.id, "[\(target)] \($0.text)") })
    }
}

private struct FailingTranslator: TranscriptTranslating {
    struct Broke: Error {}
    var providerName: String { "mock" }

    func translate(_ texts: [(id: Int, text: String)], from source: String?, to target: String) async throws -> [Int: String] {
        throw Broke()
    }
}

@MainActor
private final class PairLog {
    var asked: [AutoTranslationQueue.Pair] = []
}

@MainActor
private final class RunLog {
    var started: [LibraryEntry.ID] = []
    var running = 0
    var mostAtOnce = 0
}

@MainActor
private func autoTranslatingModel(_ label: String, takes: Set<AutoTranslateTake> = AutoTranslateTake.all) -> AppModel {
    let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(label))
    model.settings.generatesCardMetadata = false
    model.batchExportPresetIDs = []
    model.settings.autoTranslate = true
    model.settings.autoTranslateTarget = "it"
    model.settings.autoTranslateTakes = takes
    return model
}

private func englishTranscript() -> Transcript {
    Transcript(
        segments: [
            TranscriptSegment(id: 0, start: 0, end: 1, text: "good morning"),
            TranscriptSegment(id: 1, start: 1, end: 2, text: "see you soon"),
        ],
        language: "en",
        modelName: "stub"
    )
}

@MainActor
@Suite("Automatic translation", .serialized)
struct AutoTranslationTests {

    @Test("queued entries translate one at a time, in the order they landed, and queueing returns at once", .timeLimit(.minutes(1)))
    func queueRunsInOrderOneAtATime() async {
        let queue = AutoTranslationQueue()
        let gate = TranslatorGate()
        let log = RunLog()
        queue.perform = { job in
            log.started.append(job.entryID)
            log.running += 1
            log.mostAtOnce = max(log.mostAtOnce, log.running)
            await gate.pass()
            log.running -= 1
            return .skipped
        }

        for id in ["a", "b", "c"] { queue.enqueue(.init(entryID: id, target: "it", engine: .apple)) }
        #expect(queue.pending.map(\.entryID) == ["a", "b", "c"])
        await gate.firstCall()
        #expect(log.started == ["a"])
        #expect(queue.pending.map(\.entryID) == ["b", "c"])
        await gate.open()
        _ = await queue.outcome(for: "c")

        #expect(log.started == ["a", "b", "c"])
        #expect(log.mostAtOnce == 1)
        #expect(queue.isIdle)
    }

    @Test("a pair that isn't downloaded asks first: a notice on the entry, no download, nothing written", .timeLimit(.minutes(1)))
    func missingPairNeverDownloadsUnasked() async throws {
        let model = autoTranslatingModel("autotranslate-missing")
        let log = PairLog()
        model.autoTranslation.pairStatusOverride = { pair in
            log.asked.append(pair)
            return .needsDownload
        }

        model.transcript = englishTranscript()
        let entry = try await model.land(RunLanding(kind: .file, transcript: englishTranscript())).value
        await model.awaitLandingSteps()
        let outcome = await model.autoTranslation.outcome(for: entry.id)

        let pair = AutoTranslationQueue.Pair(source: "en", target: "it")
        #expect(outcome == .needsDownload(pair))
        #expect(log.asked == [pair])
        #expect(model.translationCoordinator.sessionConfiguration == nil)
        #expect(try await model.library.load(entry.id).document.transcript.translation == nil)
        #expect(model.selectedEntryID == entry.id)
        #expect(model.autoTranslationNotice == .needsDownload(pair))
    }

    @Test("a line edited while the translation runs keeps the edit and loses only its own translation", .timeLimit(.minutes(1)))
    func editDuringRunIsNotOverwritten() async throws {
        let model = autoTranslatingModel("autotranslate-edit")
        let gate = TranslatorGate()
        model.translationCoordinator.translatorOverride = GatedTranslator(gate: gate)

        model.transcript = englishTranscript()
        let entry = try await model.land(RunLanding(kind: .file, transcript: englishTranscript())).value
        await gate.firstCall()
        #expect(model.selectedEntryID == entry.id)
        #expect(model.autoTranslationNotice == .translating(target: "it"))

        model.editSegment(id: 0, newText: "good evening")
        await gate.open()
        let outcome = await model.autoTranslation.outcome(for: entry.id)

        guard case .landed(let landed) = outcome else {
            Issue.record("expected a landed translation, got \(outcome)")
            return
        }
        #expect(landed.segments == [1: "[it] see you soon"])
        #expect(model.transcript?.segments.first?.text == "good evening")
        #expect(model.transcript?.translation?.segments == [1: "[it] see you soon"])
        await model.flushPendingTranscriptSave()
        let stored = try await model.library.load(entry.id).document.transcript
        #expect(stored.segments.first?.text == "good evening")
        #expect(stored.translation?.segments == [1: "[it] see you soon"])
    }

    @Test("an entry edited in the library while it translates out of sight keeps the edit", .timeLimit(.minutes(1)))
    func storeEditDuringRunIsNotOverwritten() async throws {
        let model = autoTranslatingModel("autotranslate-store-edit", takes: [.recordings])
        let gate = TranslatorGate()
        model.translationCoordinator.translatorOverride = GatedTranslator(gate: gate)

        let entry = try await model.library.add(transcript: englishTranscript(), audioSource: nil)
        model.queueAutoTranslation(for: entry, landing: RunLanding(kind: .recording, transcript: englishTranscript()))
        await gate.firstCall()
        try await model.library.mutateTranscript(for: entry.id) { $0.segments[1].text = "see you later" }
        await gate.open()

        guard case .landed(let landed) = await model.autoTranslation.outcome(for: entry.id) else {
            Issue.record("expected a landed translation")
            return
        }
        #expect(landed.segments == [0: "[it] good morning"])
        let stored = try await model.library.load(entry.id).document.transcript
        #expect(stored.segments.map(\.text) == ["good morning", "see you later"])
        #expect(stored.translation?.segments == [0: "[it] good morning"])
    }

    @Test("a translation made by hand while the automatic one runs is kept", .timeLimit(.minutes(1)))
    func manualTranslationWins() async throws {
        let model = autoTranslatingModel("autotranslate-manual", takes: [.recordings])
        let gate = TranslatorGate()
        model.translationCoordinator.translatorOverride = GatedTranslator(gate: gate)

        let entry = try await model.library.add(transcript: englishTranscript(), audioSource: nil)
        model.queueAutoTranslation(for: entry, landing: RunLanding(kind: .recording, transcript: englishTranscript()))
        await gate.firstCall()
        let manual = TranscriptTranslation(targetLanguage: "fr", segments: [0: "bonjour"], createdAt: Date(), provider: "mock")
        try await model.library.setTranslation(manual, for: entry.id)
        await gate.open()

        #expect(await model.autoTranslation.outcome(for: entry.id) == .skipped)
        let stored = try await model.library.load(entry.id).document.transcript.translation
        #expect(stored?.targetLanguage == "fr")
        #expect(stored?.segments == manual.segments)
    }

    @Test("Settings pick the takes, a watched folder can override them, and a transcript in the target language is left alone")
    func targetsFollowTheSettings() async throws {
        let model = autoTranslatingModel("autotranslate-scope", takes: [.files])
        let entry = try await model.library.add(transcript: englishTranscript(), audioSource: nil)

        #expect(model.autoTranslateTarget(for: entry, landing: RunLanding(kind: .file, transcript: englishTranscript())) == "it")
        #expect(model.autoTranslateTarget(for: entry, landing: RunLanding(kind: .recording, transcript: englishTranscript())) == nil)
        var arrival = RunLanding(kind: .arrival, transcript: englishTranscript())
        arrival.watchedOptions = WatchedFolderOptions()
        #expect(model.autoTranslateTarget(for: entry, landing: arrival) == nil)
        arrival.watchedOptions?.translates = true
        arrival.watchedOptions?.translationTarget = "de"
        #expect(model.autoTranslateTarget(for: entry, landing: arrival) == "de")
        model.settings.autoTranslateTakes = [.files, .watchedFolders]
        arrival.watchedOptions?.translates = false
        #expect(model.autoTranslateTarget(for: entry, landing: arrival) == nil)
        arrival.watchedOptions?.translates = nil
        #expect(model.autoTranslateTarget(for: entry, landing: arrival) == "it")
        model.settings.autoTranslateTarget = "en"
        #expect(model.queueAutoTranslation(for: entry, landing: RunLanding(kind: .file, transcript: englishTranscript())) == nil)
        #expect(model.autoTranslation.isIdle)
    }

    @Test("a rule for the spoken language picks its own language or leaves the transcript alone; a folder's own language still wins")
    func rulesBySpokenLanguage() async throws {
        let model = autoTranslatingModel("autotranslate-rules", takes: [.files, .watchedFolders])
        model.settings.autoTranslateRules = [AutoTranslateRule(source: "en", target: "de"), AutoTranslateRule(source: "fr", target: nil)]
        let entry = try await model.library.add(transcript: englishTranscript(), audioSource: nil)
        func landing(_ language: String) -> RunLanding {
            var transcript = englishTranscript()
            transcript.language = language
            return RunLanding(kind: .file, transcript: transcript)
        }

        #expect(model.autoTranslateTarget(for: entry, landing: landing("en")) == "de")
        #expect(model.autoTranslateTarget(for: entry, landing: landing("en-US")) == "de")
        #expect(model.autoTranslateTarget(for: entry, landing: landing("fr")) == nil)
        #expect(model.autoTranslateTarget(for: entry, landing: landing("es")) == "it")
        var arrival = RunLanding(kind: .arrival, transcript: englishTranscript())
        arrival.watchedOptions = WatchedFolderOptions()
        arrival.watchedOptions?.translates = true
        arrival.watchedOptions?.translationTarget = "es"
        #expect(model.autoTranslateTarget(for: entry, landing: arrival) == "es")

        let relaunched = AppModel(skipBootstrap: true, defaults: model.defaults, libraryURL: makeTempLibraryURL("autotranslate-rules-2"))
        #expect(relaunched.settings.autoTranslateRules == model.settings.autoTranslateRules)
    }

    @MainActor
    private func subtitleModel(_ label: String, translator: any TranscriptTranslating) throws -> (model: AppModel, folder: URL, audio: URL) {
        let model = autoTranslatingModel(label)
        model.sweptFolders = { [] }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-at-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let audio = folder.appendingPathComponent("clip.wav")
        try Data("fake".utf8).write(to: audio)
        model.autoExportRules = [
            AutoExportRule(sourceExtensions: ["wav"], presetIDs: [ExportPreset.builtIn(for: .srt)!.id], addsTranslation: true)
        ]
        model.translationCoordinator.translatorOverride = translator
        return (model, folder, audio)
    }

    @MainActor
    private func landSubtitled(_ model: AppModel, audio: URL) async throws {
        var landing = RunLanding(kind: .file, transcript: englishTranscript())
        landing.audioSource = audio
        _ = try await model.land(landing).value
        await model.awaitLandingSteps()
        await model.autoTranslation.lastExport?.value
    }

    @Test("the translated subtitle copy is written when every line has a translation", .timeLimit(.minutes(1)))
    func completeTranslationWritesTheCopy() async throws {
        let (model, folder, audio) = try subtitleModel("copy-full", translator: DroppingTranslator(dropping: []))
        defer { try? FileManager.default.removeItem(at: folder) }
        try await landSubtitled(model, audio: audio)

        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(names == ["clip.it.srt", "clip.srt", "clip.wav"])
        #expect(model.exportNotice == nil)
    }

    @Test("a translation that misses a line writes no copy and says so", .timeLimit(.minutes(1)))
    func partialTranslationWritesNoCopy() async throws {
        let (model, folder, audio) = try subtitleModel("copy-partial", translator: DroppingTranslator(dropping: [1]))
        defer { try? FileManager.default.removeItem(at: folder) }
        try await landSubtitled(model, audio: audio)

        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(names == ["clip.srt", "clip.wav"])
        #expect(model.exportNotice?.message.contains("without a translated copy") == true)
    }

    @Test("the translated copy follows an original that was numbered", .timeLimit(.minutes(1)))
    func copyFollowsNumberedOriginal() async throws {
        let (model, folder, audio) = try subtitleModel("copy-numbered", translator: DroppingTranslator(dropping: []))
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("someone else's".utf8).write(to: folder.appendingPathComponent("clip.srt"))
        try await landSubtitled(model, audio: audio)

        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(names == ["clip (2).it.srt", "clip (2).srt", "clip.srt", "clip.wav"])
    }

    @Test("a failed run leaves a quiet notice on the entry that Dismiss clears", .timeLimit(.minutes(1)))
    func failedRunLeavesNotice() async throws {
        let model = autoTranslatingModel("autotranslate-failed")
        model.translationCoordinator.translatorOverride = FailingTranslator()
        model.transcript = englishTranscript()
        let entry = try await model.land(RunLanding(kind: .file, transcript: englishTranscript())).value
        await model.awaitLandingSteps()
        let outcome = await model.autoTranslation.outcome(for: entry.id)
        #expect(outcome == .failed)

        #expect(model.autoTranslationNotice == .failed(target: "it"))
        model.dismissAutoTranslationNotice()
        #expect(model.autoTranslationNotice == nil)
    }

    @Test("an entry queued behind a running one reads as waiting", .timeLimit(.minutes(1)))
    func queuedEntryReadsAsWaiting() async throws {
        let model = autoTranslatingModel("autotranslate-waiting")
        let gate = TranslatorGate()
        model.translationCoordinator.translatorOverride = GatedTranslator(gate: gate)
        let first = try await model.land(RunLanding(kind: .file, transcript: englishTranscript())).value
        await gate.firstCall()
        let second = try await model.land(RunLanding(kind: .file, transcript: englishTranscript())).value

        #expect(model.autoTranslationNotice == .translating(target: "it"))
        model.selectedEntryID = second.id
        #expect(model.autoTranslationNotice == .waiting(target: "it"))
        await gate.open()
        _ = await model.autoTranslation.outcome(for: second.id)
        #expect(first.id != second.id)
    }

    @Test("an entry moved to Recently Deleted while it translates gets nothing written", .timeLimit(.minutes(1)))
    func trashedEntryIsLeftAlone() async throws {
        let model = autoTranslatingModel("autotranslate-trashed", takes: [.recordings])
        let gate = TranslatorGate()
        model.translationCoordinator.translatorOverride = GatedTranslator(gate: gate)
        let entry = try await model.library.add(transcript: englishTranscript(), audioSource: nil)
        model.queueAutoTranslation(for: entry, landing: RunLanding(kind: .recording, transcript: englishTranscript()))
        await gate.firstCall()
        try await model.library.delete(entry.id)
        await gate.open()

        #expect(await model.autoTranslation.outcome(for: entry.id) == .skipped)
        #expect(try await model.library.load(entry.id).document.transcript.translation == nil)
    }

    @Test("a transcript with no settled language is skipped by the AI engine too", .timeLimit(.minutes(1)))
    func unknownLanguageIsSkippedByEveryEngine() async throws {
        let model = autoTranslatingModel("autotranslate-unknown", takes: [.recordings])
        var unknown = englishTranscript()
        unknown.language = "auto"
        let entry = try await model.library.add(transcript: unknown, audioSource: nil)

        let outcome = await model.runAutoTranslation(.init(entryID: entry.id, target: "it", engine: .ai))
        #expect(outcome == .skipped)
        #expect(try await model.library.load(entry.id).document.transcript.translation == nil)
    }

    @Test("a translation covers a transcript only when every line has one")
    func coverage() {
        let transcript = englishTranscript()
        func translation(_ ids: [Int]) -> TranscriptTranslation {
            TranscriptTranslation(
                targetLanguage: "it", segments: Dictionary(uniqueKeysWithValues: ids.map { ($0, "x") }), createdAt: Date(), provider: "mock"
            )
        }
        #expect(AppModel.covers(translation([0, 1]), every: transcript))
        #expect(!AppModel.covers(translation([1]), every: transcript))
    }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Automatic translation in a batch", .serialized)
    struct AutoTranslationBatchTests {

        private func makeWAV(_ label: String) throws -> URL {
            let sampleRate = 16_000, bytesPerSample = 2
            let dataBytes = Int(Double(sampleRate) * 0.3) * bytesPerSample
            var data = Data()
            func ascii(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
            func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            ascii("RIFF"); le32(UInt32(36 + dataBytes)); ascii("WAVE")
            ascii("fmt "); le32(16); le16(1); le16(1)
            le32(UInt32(sampleRate)); le32(UInt32(sampleRate * bytesPerSample))
            le16(UInt16(bytesPerSample)); le16(UInt16(bytesPerSample * 8))
            ascii("data"); le32(UInt32(dataBytes))
            data.append(Data(count: dataBytes))
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("parola-autotranslate-\(label)-\(UUID().uuidString).wav")
            try data.write(to: url)
            return url
        }

        @Test("a batch runs every file while the first translation is held, then each file translates once, one at a time", .timeLimit(.minutes(1)))
        func translationNeverHoldsTheBatch() async throws {
            try await withMocksCleared(.transcriber) {
                await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(
                    segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "batch words")], language: "en"
                ))
                let model = autoTranslatingModel("autotranslate-batch", takes: [.batch])
                model.settings.selectedModel = "apple-speech-analyzer"
                let gate = TranslatorGate()
                model.translationCoordinator.translatorOverride = GatedTranslator(gate: gate)
                let log = RunLog()
                model.autoTranslation.perform = { job in
                    log.started.append(job.entryID)
                    log.running += 1
                    log.mostAtOnce = max(log.mostAtOnce, log.running)
                    let outcome = await model.runAutoTranslation(job)
                    log.running -= 1
                    return outcome
                }
                let files = try ["first", "second", "third"].map(makeWAV)
                defer { for file in files { try? FileManager.default.removeItem(at: file) } }

                model.startBatch(urls: files)
                await model.batchTask?.value
                await model.batchClosingRefresh?.value
                await model.awaitLandingSteps()

                #expect(model.batchJobs.map(\.url) == files)
                let allDone = model.batchJobs.allSatisfy { $0.status == .done }
                #expect(allDone)
                let entries = model.batchJobs.compactMap(\.entryID)
                #expect(entries.count == 3)
                await waitUntil { entries.allSatisfy { model.autoTranslation.isQueuedOrRunning($0) } }
                await gate.firstCall()
                #expect(await gate.calls == 1)

                await gate.open()
                for id in entries {
                    guard case .landed = await model.autoTranslation.outcome(for: id) else {
                        Issue.record("entry \(id) wasn't translated")
                        continue
                    }
                }
                #expect(Set(log.started) == Set(entries))
                #expect(log.started.count == 3)
                #expect(log.mostAtOnce == 1)
                model.clearBatch()
            }
        }
    }
}
