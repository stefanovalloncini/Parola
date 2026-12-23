import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Burn subtitles")
struct BurnSubtitlesTests {

    private func makeIsolatedDefaults() -> UserDefaults {
        temporaryDefaults()
    }

    private func makeModel(
        defaults: UserDefaults? = nil,
        filePicker: FilePicker? = nil,
        burn: BurnController.StandIns? = nil
    ) -> AppModel {
        AppModel(
            skipBootstrap: true,
            defaults: defaults ?? makeIsolatedDefaults(),
            filePicker: filePicker ?? TestFilePicker(),
            libraryURL: makeTempLibraryURL("burn"),
            burnStandIns: burn
        )
    }

    private static func makeTranscript() -> Transcript {
        Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "hi")],
            language: "en",
            modelName: "stub"
        )
    }

    private static func waitUntil(
        timeout: TimeInterval = 30,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: - Bridge

    @Test("the bridge reports a burn's state, progress and output")
    func bridgeBurnState() {
        let output = URL(fileURLWithPath: "/tmp/clip (captioned).mp4")
        #expect(ParolaAutomationServer.burnState(nil) == .null)
        #expect(ParolaAutomationServer.burnState(BurnJob(id: UUID(), output: output, state: .running(progress: 0.4))) == .object([
            "state": .string("running"), "progress": .double(0.4), "output": .string(output.path),
        ]))
        #expect(ParolaAutomationServer.burnState(BurnJob(id: UUID(), output: output, state: .failed(message: "boom"))) == .object([
            "state": .string("failed"), "message": .string("boom"), "output": .string(output.path),
        ]))
    }

    // MARK: - Style mapping

    @Test("font sizes map small, medium, large to real point sizes")
    func fontSizePoints() {
        #expect(BurnFontSize.small.pointSize == 22)
        #expect(BurnFontSize.medium.pointSize == 28)
        #expect(BurnFontSize.large.pointSize == 36)
    }

    @Test("the style factory maps choices onto SubtitleBurner.Style without inventing fields")
    func styleMapping() {
        let styled = SubtitleBurner.Style.make(fontSize: .large, textColor: .yellow, outline: false)
        #expect(styled.fontSize == 36)
        #expect(styled.textColor.components?.first == 1)
        #expect((styled.textColor.components?[2] ?? 1) < 0.5)
        #expect(styled.strokeWidth == 0)

        let defaults = SubtitleBurner.Style.make(fontSize: .medium, textColor: .white, outline: true)
        let stock = SubtitleBurner.Style()
        #expect(defaults.fontSize == stock.fontSize)
        #expect(defaults.fontName == stock.fontName)
        #expect(defaults.bottomInset == stock.bottomInset)
        #expect(defaults.strokeWidth == stock.strokeWidth)
    }

    @Test("burn style choices persist to defaults and reload")
    func styleChoicesRoundTrip() {
        let defaults = makeIsolatedDefaults()
        let model = makeModel(defaults: defaults)

        model.settings.burnFontSizeRaw = BurnFontSize.large.rawValue
        model.settings.burnTextColorRaw = BurnTextColor.yellow.rawValue
        model.settings.burnOutline = false

        #expect(defaults.string(forKey: "burnFontSize") == "large")
        #expect(defaults.string(forKey: "burnTextColor") == "yellow")
        #expect(defaults.bool(forKey: "burnOutline") == false)

        let fresh = makeModel(defaults: defaults)
        #expect(fresh.settings.burnFontSize == .large)
        #expect(fresh.settings.burnTextColor == .yellow)
        #expect(fresh.settings.burnOutline == false)
    }

    // MARK: - Flow

    @Test("requestBurnSubtitles opens the style sheet only with a transcript")
    func requestOpensSheet() {
        let model = makeModel()
        model.burn.requestBurnSubtitles()
        #expect(model.burn.burnSheetOpen == false)

        model.transcript = Self.makeTranscript()
        model.burn.requestBurnSubtitles()
        #expect(model.burn.burnSheetOpen)
    }

    private func makeBurnModel(
        picker: TestFilePicker,
        operation: @escaping @Sendable (Transcript, URL, URL, SubtitleBurner.Style, @escaping @Sendable (Double) -> Void) async throws -> Void
    ) -> AppModel {
        makeModel(filePicker: picker, burn: .init(operation: { transcript, video, _, output, style, progress in
            try await operation(transcript, video, output, style, progress)
        }))
    }

    @discardableResult
    private func startBurn(_ model: AppModel, picker: TestFilePicker, output: String = "out.mp4") async -> Task<Void, Never>? {
        let dir = FileManager.default.temporaryDirectory
        await picker.queueInputResponse([dir.appendingPathComponent("in.mp4")])
        await picker.queueSaveResponse(dir.appendingPathComponent(output))
        return model.burn.burnSubtitlesIntoVideo()
    }

    @Test("a burn reports its progress in its own job and leaves the phase alone")
    func burnReportsProgressAndFinishes() async {
        let picker = TestFilePicker()
        let (release, letGo) = AsyncStream<Void>.makeStream()
        let model = makeBurnModel(picker: picker) { _, _, _, _, progress in
            progress(0.5)
            for await _ in release { break }
            progress(1.0)
        }
        model.transcript = Self.makeTranscript()
        model.phase = .ready

        let burning = await startBurn(model, picker: picker)

        await Self.waitUntil { model.burn.burnJob?.state == .running(progress: 0.5) }
        #expect(model.burn.burnJob?.state == .running(progress: 0.5))
        #expect(model.phase == .ready)
        #expect(model.canCancel)

        letGo.finish()
        await burning?.value
        #expect(model.burn.burnJob?.state == .finished)
        #expect(model.burn.burnJob?.output.lastPathComponent == "out.mp4")
        #expect(model.phase == .ready)
        #expect(model.canCancel == false)

        model.burn.dismissBurnJob()
        #expect(model.burn.burnJob == nil)
    }

    @Test("a progress report that lands after the burn ended doesn't bring it back")
    func lateProgressIsIgnored() async {
        let picker = TestFilePicker()
        let late = LateProgress()
        let model = makeBurnModel(picker: picker) { _, _, _, _, progress in
            await late.keep(progress)
        }
        model.transcript = Self.makeTranscript()

        await startBurn(model, picker: picker)?.value

        await late.fire(0.3)
        await settle()
        #expect(model.burn.burnJob?.state == .finished)
    }

    @Test("with only a burn running, Cancel stops it and the transcript stays open")
    func cancelStopsBurn() async {
        let picker = TestFilePicker()
        let model = makeBurnModel(picker: picker) { _, _, _, _, progress in
            progress(0.25)
            try await Task.sleep(for: .seconds(60))
        }
        model.transcript = Self.makeTranscript()
        model.phase = .ready

        await startBurn(model, picker: picker)
        await Self.waitUntil { model.burn.burnIsRunning }
        #expect(model.canCancel)

        model.cancelCurrentWork()

        await Self.waitUntil { model.burn.burnJob == nil && !model.canCancel }
        #expect(model.phase == .ready)
        #expect(model.burn.burnJob == nil)
        #expect(model.canCancel == false)
    }

    @Test("a quit asks before it ends a burn, a no keeps it going, and a yes waits for the burn's clean-up and leaves an older video alone")
    func quitAsksBeforeEndingABurn() async throws {
        let picker = TestFilePicker()
        let model = makeBurnModel(picker: picker) { _, _, output, _, progress in
            let unfinished = output.appendingPathExtension("unfinished")
            try Data("half".utf8).write(to: unfinished)
            defer { try? FileManager.default.removeItem(at: unfinished) }
            progress(0.25)
            try await Task.sleep(for: .seconds(60))
        }
        model.transcript = Self.makeTranscript()
        let name = "quit-\(UUID().uuidString).mp4"
        let older = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try Data("older".utf8).write(to: older)
        defer { try? FileManager.default.removeItem(at: older) }
        await startBurn(model, picker: picker, output: name)
        await Self.waitUntil { model.burn.burnJob?.state == .running(progress: 0.25) }
        let output = try #require(model.burn.burnJob?.output)
        var asked: [QuitLoss] = []

        let refused = AppDelegate.terminateReply(
            for: model, ask: { .keepRecording }, askAboutLoss: { asked.append($0); return false }, backstop: nil
        ) { _ in }
        #expect(refused == .terminateCancel)
        #expect(asked == [.video(name: name)])
        #expect(model.burn.burnIsRunning)
        #expect(!model.quitPending)

        var quits: Bool?
        let reply = AppDelegate.terminateReply(
            for: model, ask: { .keepRecording }, askAboutLoss: { _ in true }, flushDiagnostics: nil, backstop: nil
        ) { quits = $0 }
        #expect(reply == .terminateLater)
        await Self.waitUntil { quits != nil }
        #expect(quits == true)
        #expect(!FileManager.default.fileExists(atPath: output.appendingPathExtension("unfinished").path))
        #expect(try Data(contentsOf: output) == Data("older".utf8))
    }

    @Test("Cancel for a run in the window leaves a burn behind it running")
    func cancelLeavesABackgroundBurn() async {
        let picker = TestFilePicker()
        let model = makeBurnModel(picker: picker) { _, _, _, _, progress in
            progress(0.25)
            try await Task.sleep(for: .seconds(60))
        }
        model.transcript = Self.makeTranscript()

        await startBurn(model, picker: picker)
        await Self.waitUntil { model.burn.burnIsRunning }
        model.batchTask = Task { try? await Task.sleep(for: .seconds(60)) }

        model.cancelCurrentWork()
        await settle()

        #expect(model.burn.burnIsRunning)
        #expect(model.canCancel)

        model.burn.cancelBurn()
        await Self.waitUntil { model.burn.burnJob == nil }
        #expect(model.burn.burnJob == nil)
    }

    @Test("a burn holds back no arrival or open")
    func burnBlocksNothing() async {
        let picker = TestFilePicker()
        let model = makeBurnModel(picker: picker) { _, _, _, _, progress in
            progress(0.25)
            try await Task.sleep(for: .seconds(60))
        }
        model.transcript = Self.makeTranscript()
        model.phase = .ready

        await startBurn(model, picker: picker)
        await Self.waitUntil { model.burn.burnIsRunning }

        #expect(!model.takeIsRunning)
        model.burn.cancelBurn()
    }

    @Test("the sheet's Outline has a key of its own, apart from the transcript's outline")
    func outlineSwitchHasItsOwnKey() throws {
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        let italian = try #require(Bundle(path: path))
        #expect(String(localized: "BurnStyle.Outline", bundle: italian) == "Contorno")
        #expect(String(localized: "BurnStyle.Outline") == "Outline")
        #expect(String(localized: "Outline", bundle: italian) == "Struttura")
    }

    @Test("dismissing the save panel abandons the burn without starting a job")
    func abandonedSavePanelLeavesPhase() async {
        let picker = TestFilePicker()
        let model = makeModel(filePicker: picker, burn: .init(operation: { _, _, _, _, _, _ in
            Issue.record("burn must not start without a destination")
        }))
        model.transcript = Self.makeTranscript()
        model.phase = .ready

        await picker.queueInputResponse([FileManager.default.temporaryDirectory.appendingPathComponent("in.mp4")])
        await picker.queueSaveResponse(nil)

        await model.burn.burnSubtitlesIntoVideo()?.value

        #expect(model.phase == .ready)
        #expect(model.burn.burnJob == nil)
        #expect(model.canCancel == false)
    }

    @Test("a failed burn says so in its strip and leaves the open transcript on screen")
    func failedBurnReportsInItsJob() async {
        let picker = TestFilePicker()
        let model = makeBurnModel(picker: picker) { _, _, _, _, _ in
            throw ParolaError.ioError("boom")
        }
        model.transcript = Self.makeTranscript()
        model.phase = .ready

        await startBurn(model, picker: picker)?.value

        guard case .failed(let message) = model.burn.burnJob?.state else {
            Issue.record("expected a failed burn, got \(String(describing: model.burn.burnJob))")
            return
        }
        #expect(message.contains("boom"))
        #expect(model.phase == .ready)
        #expect(model.transcript != nil)
    }

    @Test("a video Apple players would stop partway is burned with its copy's sound, any other with its own")
    func burnCarriesTheCopysSound() async {
        for copy in [URL(fileURLWithPath: "/tmp/playback-copy.m4a"), nil] {
            let picker = TestFilePicker()
            let video = FileManager.default.temporaryDirectory.appendingPathComponent("in.mp4")
            let asked = BurnSounds()
            let burned = BurnSounds()
            let model = makeModel(filePicker: picker, burn: .init(
                operation: { _, _, sound, _, _, _ in await burned.note(sound) },
                sound: { url in await asked.note(url); return copy }
            ))
            model.transcript = Self.makeTranscript()
            await picker.queueInputResponse([video])
            await picker.queueSaveResponse(FileManager.default.temporaryDirectory.appendingPathComponent("out.mp4"))

            await model.burn.burnSubtitlesIntoVideo()?.value

            #expect(await asked.seen == [video])
            #expect(await burned.seen == [copy])
        }
    }

    @Test("a second burn can't start while one runs")
    func oneBurnAtATime() async {
        let picker = TestFilePicker()
        let model = makeBurnModel(picker: picker) { _, _, _, _, progress in
            progress(0.25)
            try await Task.sleep(for: .seconds(60))
        }
        model.transcript = Self.makeTranscript()

        await startBurn(model, picker: picker)
        await Self.waitUntil { model.burn.burnIsRunning }

        model.burn.requestBurnSubtitles()
        #expect(model.burn.burnSheetOpen == false)
        model.burn.cancelBurn()
    }
}

private actor LateProgress {
    private var report: (@Sendable (Double) -> Void)?

    func keep(_ report: @escaping @Sendable (Double) -> Void) {
        self.report = report
    }

    func fire(_ value: Double) {
        report?(value)
    }
}

private actor BurnSounds {
    private(set) var seen: [URL?] = []

    func note(_ url: URL?) {
        seen.append(url)
    }
}
