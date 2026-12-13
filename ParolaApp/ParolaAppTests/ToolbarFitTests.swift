import Foundation
import ParolaCore
import Testing
@testable import Parola
import ParolaTestSupport

enum FitFixtures {
    static let english = ToolbarFitKey(
        language: "en", paneTitles: ["Transcript", "Summary", "Chat"], readButtonDrawn: true, take: .none, sidebarHidden: false, hasRecord: true, recordOffersModes: true,
        hasAskAI: true, recordTitle: "Record", searchActive: false, reading: .none
    )
    static let italian = ToolbarFitKey(
        language: "it", paneTitles: ["Trascrizione", "Riassunto", "Chat"], readButtonDrawn: true, take: .none, sidebarHidden: false, hasRecord: true, recordOffersModes: true,
        hasAskAI: true, recordTitle: "Registra", searchActive: false, reading: .none
    )

    static func reading(_ key: ToolbarFitKey, _ title: String = "Transcript · Mock Premium", replacesReadButton: Bool = false) -> ToolbarFitKey {
        var copy = key
        copy.reading = .active(sourceTitle: title, replacesReadButton: replacesReadButton)
        return copy
    }
}

@MainActor
@Suite("Toolbar fit")
struct ToolbarFitTests {
    static func table(_ key: ToolbarFitKey) -> ToolbarFitTable {
        .make(key: key, textWidth: ToolbarFitModel.measure)
    }

    @Test("each fold asks for less width than the one before, from the minimal reading down", arguments: [FitFixtures.english, FitFixtures.italian])
    func foldOrder(key: ToolbarFitKey) {
        let table = Self.table(key)
        let folds: [ToolbarFit] = [.minimalReading, .noNew, .more, .moreWithFormat, .iconPicker, .iconRecord, .readFolded, .menuPicker]
        for (richer, poorer) in zip(folds, folds.dropFirst()) {
            #expect(table.threshold(poorer) < table.threshold(richer), "\(poorer) needs \(table.threshold(poorer)), \(richer) needs \(table.threshold(richer))")
        }
    }

    @Test("with no reading the reading tiers share one threshold; with one they step down", arguments: [FitFixtures.english, FitFixtures.italian])
    func readingSteps(key: ToolbarFitKey) {
        let idle = Self.table(key)
        #expect(idle.threshold(.full) == idle.threshold(.compactReading))
        #expect(idle.threshold(.compactReading) == idle.threshold(.minimalReading))
        let reading = Self.table(FitFixtures.reading(key))
        #expect(reading.threshold(.full) > reading.threshold(.compactReading))
        #expect(reading.threshold(.compactReading) > reading.threshold(.minimalReading))
    }

    @Test("the pane picker and the Record label are wider in Italian, so the tiers ask for more")
    func italianNeedsMore() {
        let en = Self.table(FitFixtures.english), it = Self.table(FitFixtures.italian)
        for tier in ToolbarFit.allCases where !tier.iconPicker && !tier.iconRecord {
            #expect(it.threshold(tier) > en.threshold(tier), "\(tier)")
        }
        #expect(it.threshold(.iconRecord) == en.threshold(.iconRecord))
    }

    @Test("a width lands on the richest tier it clears", arguments: [FitFixtures.english, FitFixtures.italian, FitFixtures.reading(FitFixtures.english), FitFixtures.reading(FitFixtures.italian)])
    func widthToTier(key: ToolbarFitKey) {
        let table = Self.table(key)
        for tier in ToolbarFit.allCases {
            let landed = table.resolve(width: table.threshold(tier), from: .full)
            #expect(table.threshold(landed) <= table.threshold(tier))
            #expect(landed <= tier)
            #expect(landed == ToolbarFit.allCases.first { table.threshold($0) <= table.threshold(tier) })
        }
        #expect(table.resolve(width: 2400, from: .iconRecord) == .full)
        #expect(table.resolve(width: 100, from: .full) == .menuPicker)
    }

    @Test("a tier is left only when the width clears its boundary by the margin, and a narrower one is taken at once")
    func hysteresis() {
        let table = Self.table(FitFixtures.english)
        let boundary = table.threshold(.noNew)
        #expect(table.threshold(.minimalReading) > boundary)
        let richer = table.threshold(.minimalReading)
        #expect(table.resolve(width: richer + ToolbarFitTable.hysteresis - 1, from: .noNew) == .noNew)
        #expect(table.resolve(width: richer + ToolbarFitTable.hysteresis, from: .noNew) == .full)
        #expect(table.resolve(width: table.threshold(.noNew) - 1, from: .noNew) == .more)
        #expect(table.resolve(width: table.threshold(.noNew), from: .noNew) == .noNew)
    }

    @Test("a width wobbling across a boundary changes the tier once")
    func noFlapping() {
        let table = Self.table(FitFixtures.english)
        let edge = table.threshold(.more)
        var tier = ToolbarFit.moreWithFormat
        var changes = 0
        for step in 0..<40 {
            let width = edge + CGFloat(step % 2 == 0 ? 3 : -3)
            let next = table.resolve(width: width, from: tier)
            if next != tier { changes += 1 }
            tier = next
        }
        #expect(changes <= 1)
    }

    @Test("the key changes with the language, the features and a reading, and only then is the table rebuilt")
    func cacheKey() {
        let fit = ToolbarFitModel()
        fit.setKey(FitFixtures.english)
        fit.setKey(FitFixtures.english)
        #expect(fit.tableBuilds == 1)
        fit.setKey(FitFixtures.italian)
        #expect(fit.tableBuilds == 2)
        var noAI = FitFixtures.italian
        noAI.paneTitles = []
        noAI.hasAskAI = false
        fit.setKey(noAI)
        #expect(fit.tableBuilds == 3)
        fit.setKey(FitFixtures.reading(noAI))
        #expect(fit.tableBuilds == 4)
        fit.setKey(FitFixtures.reading(noAI, "Summary · Mock Premium"))
        #expect(fit.tableBuilds == 5)
        fit.setKey(FitFixtures.reading(noAI, "Summary · Mock Premium"))
        #expect(fit.tableBuilds == 5)
    }

    @Test("a take's key holds its clock with every digit a 0, so it changes only as the clock gains a digit, and the titles its buttons show")
    func takeKey() {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var take = RecordingSession(takeID: 1, source: .microphone, category: .transcription, title: "R", isStreaming: false, arming: .startingCapture)
        #expect(ToolbarFitKey.Take(take, at: start) == ToolbarFitKey.Take(isPaused: false, clock: "…", buttonTitles: ["Cancel"]))
        take.markCapturing(at: start)
        let clocks = [5.0, 590, 600, 3599, 3600, 36_000].map { ToolbarFitKey.Take(take, at: start.addingTimeInterval($0)).clock }
        #expect(clocks == ["0:00", "0:00", "00:00", "00:00", "0:00:00", "00:00:00"])
        #expect(ToolbarFitKey.Take(take, at: start.addingTimeInterval(5)) == ToolbarFitKey.Take(take, at: start.addingTimeInterval(590)))
        take.pause(at: start.addingTimeInterval(700))
        let paused = ToolbarFitKey.Take(take, at: start.addingTimeInterval(4000))
        #expect(paused == ToolbarFitKey.Take(isPaused: true, clock: "00:00", buttonTitles: ["Resume", "Stop"]))
    }

    @Test("the live key follows the model's reading, features and language")
    func liveKey() async {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("toolbar-fit"))
        let idle = ToolbarFitKey.current(for: model)
        #expect(idle.reading == .none)
        #expect(idle.hasRecord == (RecordControl.primarySource(features: model.features) != nil))
        model.transcript = EntryWindowTestSupport.transcript(texts: ["One two three four."], speakers: [])
        model.phase = .ready
        await model.readAloud(ReadAloudRequest(kind: .transcript))
        await waitUntil { model.readAloud.state == .reading }
        guard case .active(let title, _) = ToolbarFitKey.current(for: model).reading else {
            Issue.record("a reading in progress is part of the key")
            return
        }
        #expect(title.hasPrefix(ReadAloudController.label(of: .transcript(fromSegment: nil))))
        await model.stopReading()
        #expect(ToolbarFitKey.current(for: model).reading == .none)
    }

    @Test("the model's tier is the one the reading item resolves against")
    func readingFollowsTheSharedTier() async {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("toolbar-fit-reading"))
        model.transcript = EntryWindowTestSupport.transcript(texts: ["One two three four."], speakers: [])
        model.phase = .ready
        await model.readAloud(ReadAloudRequest(kind: .transcript))
        await waitUntil { model.readAloud.state == .reading }
        for (tier, layout) in [
            (ToolbarFit.full, NowReadingLayout.full), (.compactReading, .compact), (.minimalReading, .minimal),
            (.noNew, .minimal), (.iconRecord, .minimal),
        ] {
            model.toolbarFit.setTier(tier)
            #expect(model.nowReadingLayout == layout, "\(tier)")
        }
        await model.stopReading()
    }

    @Test("the folds the tiers name")
    func foldFlags() {
        #expect(ToolbarFit.full.showsNewButton && ToolbarFit.minimalReading.showsNewButton)
        #expect(!ToolbarFit.noNew.showsNewButton)
        #expect(!ToolbarFit.noNew.foldsAskAndShare && ToolbarFit.more.foldsAskAndShare)
        #expect(!ToolbarFit.more.foldsFormat && ToolbarFit.moreWithFormat.foldsFormat)
        #expect(!ToolbarFit.moreWithFormat.iconPicker && ToolbarFit.iconPicker.iconPicker)
        #expect(!ToolbarFit.iconPicker.iconRecord && ToolbarFit.iconRecord.iconRecord)
        #expect(!ToolbarFit.iconRecord.foldsReadAloud && ToolbarFit.readFolded.foldsReadAloud)
        #expect(!ToolbarFit.readFolded.menuPicker && ToolbarFit.menuPicker.menuPicker && ToolbarFit.menuPicker.iconPicker)
    }

    @Test("a reading of the shown entry takes the read button's place, so it asks for less than both together", arguments: [FitFixtures.english, FitFixtures.italian])
    func readingReplacesTheReadButton(key: ToolbarFitKey) {
        let alongside = Self.table(FitFixtures.reading(key))
        let replacing = Self.table(FitFixtures.reading(key, replacesReadButton: true))
        for tier in ToolbarFit.allCases where !tier.foldsReadAloud {
            #expect(replacing.threshold(tier) == alongside.threshold(tier) - ToolbarItemWidth.readAloud, "\(tier)")
        }
    }

    @Test("the item replaces the read button only for an entry on screen, and only while it plays or waits")
    func replacementFollowsTheShownEntry() async throws {
        let model = EntryWindowTestSupport.makeModel("toolbar-fit-shown")
        let first = try await EntryWindowTestSupport.seed(model, texts: ["One two three four."], speakers: [nil], audio: nil)
        let second = try await EntryWindowTestSupport.seed(model, texts: ["Five six seven eight."], speakers: [nil], audio: nil)
        model.loadEntry(first.id)
        await waitUntil { model.hasTranscript && model.transcriptToolbarShows }
        #expect(!model.readingIsOfShownEntry)
        model.readAloud.mockVoice?.install(msPerUnit: 60_000, failAtUnit: nil)
        await model.readAloud(ReadAloudRequest(kind: .transcript))
        await waitUntil { model.readAloud.state == .reading }
        #expect(model.readingIsOfShownEntry)
        await model.pauseReading()
        #expect(model.readingIsOfShownEntry)

        model.loadEntry(second.id)
        await waitUntil { model.selectedEntryID == second.id && model.hasTranscript }
        #expect(!model.readingIsOfShownEntry)
        #expect(model.nowReadingLayout != .hidden)
        await model.stopReading()
        #expect(!model.readingIsOfShownEntry)
    }

    @Test("an open search field never asks for less room than the resting one, and a tier without + asks for the expanded field", arguments: [FitFixtures.english, FitFixtures.italian])
    func searchFieldAsksForRoom(key: ToolbarFitKey) {
        var active = key
        active.searchActive = true
        #expect(active != key)
        let resting = Self.table(key), editing = Self.table(active)
        for tier in ToolbarFit.allCases {
            #expect(editing.threshold(tier) >= resting.threshold(tier), "\(tier)")
            if !tier.showsNewButton {
                #expect(editing.threshold(tier) == resting.threshold(tier) - ToolbarItemWidth.search + ToolbarItemWidth.searchExpanded, "\(tier)")
            }
        }
    }

    @Test("+ is the first fold: it stays only while the open search field and a gap fit beside it", arguments: [FitFixtures.english, FitFixtures.italian])
    func newFoldsBeforeTheSearchField(key: ToolbarFitKey) {
        typealias W = ToolbarItemWidth
        let table = Self.table(key)
        let cost = W.new + W.recordNewGap + W.searchFieldMinimum + W.breathingGap - W.search
        #expect(table.threshold(.full) - table.threshold(.noNew) == cost)
    }

    @Test("an open info column takes the toggle and the search field off the content section, so every tier asks for less", arguments: [FitFixtures.english, FitFixtures.italian])
    func columnShownAsksForLess(key: ToolbarFitKey) {
        var shown = key
        shown.columnShown = true
        let closed = Self.table(key), open = Self.table(shown)
        for tier in ToolbarFit.allCases {
            #expect(open.threshold(tier) < closed.threshold(tier), "\(tier)")
        }
    }

    @Test("the model follows the search field's focus")
    func searchFocusReachesTheKey() {
        let model = EntryWindowTestSupport.makeModel("toolbar-fit-search")
        #expect(!ToolbarFitKey.current(for: model).searchActive)
        model.toolbarFit.setSearchActive(true)
        #expect(ToolbarFitKey.current(for: model).searchActive)
        model.toolbarFit.setSearchActive(false)
        #expect(!ToolbarFitKey.current(for: model).searchActive)
    }

    @Test("while the window is dragged to size a fold lands at once and an unfold waits for the drag to end; a new table's first reading lands at once")
    func unfoldsWaitForTheResizeToEnd() {
        let fit = ToolbarFitModel()
        fit.setKey(FitFixtures.english)
        fit.apply(ToolbarFitReading(tier: .noNew, titleFits: true, spare: 0), holding: true)
        #expect(fit.tier == .noNew)
        #expect(fit.titleFits)

        fit.apply(ToolbarFitReading(tier: .more, titleFits: false, spare: 0), holding: true)
        #expect(fit.tier == .more)
        #expect(!fit.titleFits)
        #expect(fit.held == nil)

        fit.apply(ToolbarFitReading(tier: .full, titleFits: true, spare: 48), holding: true)
        #expect(fit.tier == .more)
        #expect(!fit.titleFits)
        #expect(fit.spare == 48)

        fit.settle()
        #expect(fit.tier == .full)
        #expect(fit.titleFits)
        #expect(fit.held == nil)
    }

    @Test("a new key while the window is dragged folds at once and waits to unfold, so the info column going mid-drag adds no items")
    func newKeyWhileDraggedHoldsItsUnfold() {
        var open = FitFixtures.english
        open.columnShown = true
        let fit = ToolbarFitModel()
        fit.setKey(open)
        fit.measure(detailWidth: 760, holding: true)
        let withColumn = fit.tier

        fit.setKey(FitFixtures.english, holding: true)
        #expect(fit.tier == withColumn)
        #expect(fit.held.map { $0.tier < withColumn } == true)

        fit.settle()
        #expect(fit.tier < withColumn)
        #expect(fit.held == nil)

        fit.setKey(open, holding: true)
        #expect(fit.tier == withColumn)
    }

    @Test("a new key reads the last width against its own table, so a table that counted the info column can't leave the tier too rich")
    func newKeyRereadsTheLastWidth() {
        var open = FitFixtures.english
        open.columnShown = true
        var closed = FitFixtures.english
        closed.searchActive = true
        #expect(Self.table(open).reading(detailWidth: 680, from: .full).tier == Self.table(open).resolve(width: 380, from: .full))

        let fit = ToolbarFitModel()
        fit.setKey(open)
        fit.measure(detailWidth: 680, holding: true)
        let withColumn = fit.tier
        fit.setKey(closed)
        let table = Self.table(closed)
        #expect(table.threshold(fit.tier) <= 680, "\(fit.tier) needs \(table.threshold(fit.tier)) at 680, from \(withColumn)")
        #expect(fit.tier == table.resolve(width: 680, from: withColumn))
    }
}

@MainActor
@Suite("Toolbar fit in a full-size window", .serialized)
struct ToolbarFitHostedTests {
    static let readAloud = "Toolbar.Transcript.Button.ReadAloud"
    static let reading = ["Toolbar.Menu.ReadingSource", "Toolbar.Menu.ReadingMinimal"]

    private func host(_ model: AppModel, width: CGFloat) -> HostedWindow {
        HostedWindow(ContentView().environment(model), width: width, height: MainWindowLayout.minimumHeight, toolbar: true, fullSizeContent: true)
    }

    /// The toolbar takes a new width within two turns of the run loop, however long each takes; the rest are margin.
    private func resize(_ hosted: HostedWindow, to width: CGFloat) {
        hosted.window.setContentSize(NSSize(width: width, height: MainWindowLayout.minimumHeight))
        hosted.host.layoutSubtreeIfNeeded()
        for _ in 0..<10 { ToolbarSweepTests.pump(0.002) }
    }

    private func overflowed(_ hosted: HostedWindow) -> [String] {
        guard let toolbar = hosted.window.toolbar else { return ["no toolbar"] }
        let visible = Set((toolbar.visibleItems ?? []).map(\.itemIdentifier))
        return toolbar.items
            .filter { !$0.itemIdentifier.rawValue.hasPrefix("NSToolbar") && !$0.itemIdentifier.rawValue.contains("splitViewSeparator") && !visible.contains($0.itemIdentifier) }
            .map { "\($0.label)|\($0.toolTip ?? "")|\(type(of: $0))" }
    }

    private func ids(_ hosted: HostedWindow) -> [String] {
        hosted.host.layoutSubtreeIfNeeded()
        return HostedAccessibility.elements(in: hosted.window).compactMap(\.identifier)
    }

    private func seeded(_ label: String, texts: [String] = ["One two three four.", "Five six seven eight.", "Nine ten eleven twelve."]) async throws -> (AppModel, [LibraryEntry]) {
        let model = EntryWindowTestSupport.makeModel(label)
        let first = try await EntryWindowTestSupport.seed(model, texts: texts, speakers: texts.map { _ in nil }, audio: nil)
        let second = try await EntryWindowTestSupport.seed(model, texts: ["Another entry."], speakers: [nil], audio: nil)
        model.loadEntry(first.id)
        await waitUntil { model.hasTranscript && model.transcriptToolbarShows }
        return (model, [first, second])
    }

    @Test("a width wobbling 3 pt around a boundary of the live toolbar changes the tier once")
    func wobbleOnTheLivePath() async throws {
        let (model, _) = try await seeded("fit-wobble")
        let hosted = host(model, width: 1300)
        defer { hosted.close() }
        for _ in 0..<6 { ToolbarSweepTests.pump(0.05) }
        let rich = model.toolbarFit.tier
        var boundary: CGFloat?
        for width in stride(from: 1300, through: 900, by: -1) {
            resize(hosted, to: CGFloat(width))
            if model.toolbarFit.tier != rich { boundary = CGFloat(width) + 1; break }
        }
        let edge = try #require(boundary)
        resize(hosted, to: 1300)
        resize(hosted, to: edge + 3)
        let start = model.toolbarFit.tier
        var changes = 0
        var last = start
        for _ in 0..<10 {
            for width in [edge - 3, edge + 3] {
                resize(hosted, to: width)
                if model.toolbarFit.tier != last { changes += 1; last = model.toolbarFit.tier }
            }
        }
        #expect(changes == 1, "\(changes) tier changes from \(start)")
    }

    @Test("the shown entry's reading is one control and no read button; another entry's reading shows both; a sentence runs no toolbar body")
    func oneReadingControl() async throws {
        let (model, entries) = try await seeded("fit-r8")
        model.readAloud.mockVoice?.install(msPerUnit: 60_000, failAtUnit: nil)
        let hosted = host(model, width: 1500)
        defer { hosted.close() }
        await model.readAloud(ReadAloudRequest(kind: .transcript))
        await waitUntil { model.readAloud.state == .reading }
        let own = await waitUntil { ids(hosted).contains { id in Self.reading.contains { id.hasSuffix($0) } } }
        #expect(own)
        #expect(!ids(hosted).contains { $0.hasSuffix(Self.readAloud) }, "the read button stays beside the reading item")
        #expect(ids(hosted).filter { id in Self.reading.contains { id.hasSuffix($0) } }.count == 1)

        BodyProbe.reset(for: model)
        await model.skipReading(by: 1)
        for _ in 0..<4 { ToolbarSweepTests.pump(0.05) }
        #expect(BodyProbe.counts(for: model)["ContentToolbar", default: 0] == 0, "\(BodyProbe.counts(for: model))")
        #expect(BodyProbe.counts(for: model)["TranscriptActionItems", default: 0] == 0, "\(BodyProbe.counts(for: model))")

        model.loadEntry(entries[1].id)
        await waitUntil { model.selectedEntryID == entries[1].id && model.hasTranscript }
        let both = await waitUntil {
            ids(hosted).contains { $0.hasSuffix(Self.readAloud) } && ids(hosted).contains { id in Self.reading.contains { id.hasSuffix($0) } }
        }
        #expect(both)
        await model.stopReading()
    }

    @Test("a take behind a transcript keeps every item in the toolbar at the widths that used to fold", arguments: [940.0, 1060.0])
    func takeBehindATranscript(width: CGFloat) async throws {
        let audio = try tempWAV("fit-take")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeRecordingModel("fit-take")
        model.libraryLoaded = true
        model.transcript = EntryWindowTestSupport.transcript(texts: ["a take runs behind this transcript"], speakers: [])
        model.phase = .ready
        model.installTestTake(source: .microphone, liveSource: StubSource(url: audio), startedAt: Date(timeIntervalSinceNow: -30))
        defer { model.endTestTake() }
        model.route = .transcript
        let hosted = host(model, width: width)
        defer { hosted.close() }
        let drawn = await waitUntil { ids(hosted).contains { $0.hasSuffix("Toolbar.Button.SessionStop") } }
        try #require(drawn)
        for next in stride(from: width + 40, through: width, by: -10) { resize(hosted, to: next) }
        for _ in 0..<6 { ToolbarSweepTests.pump(0.05) }
        #expect(overflowed(hosted).isEmpty, "\(width) pt: \(overflowed(hosted))")
    }

    @Test(
        "no width from 920 to 1720, narrowing or widening, pushes an item into the » overflow",
        arguments: ["idle", "reading", "paused take", "take past an hour", "paused take past an hour"]
    )
    func nothingOverflowsAcrossWidths(state: String) async throws {
        let audio = try tempWAV("fit-matrix")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model: AppModel
        if state.contains("take") {
            model = makeRecordingModel("fit-matrix-take")
            model.libraryLoaded = true
            model.transcript = EntryWindowTestSupport.transcript(texts: ["a take runs behind this transcript"], speakers: [])
            model.phase = .ready
            let elapsed: TimeInterval = state.hasSuffix("past an hour") ? 3725 : 30
            model.installTestTake(source: .microphone, liveSource: StubSource(url: audio), startedAt: Date(timeIntervalSinceNow: -elapsed))
            if state.hasPrefix("paused") { model.updateSession(of: model.recording?.takeID) { $0.pause(at: Date()) } }
            model.route = .transcript
        } else {
            model = try await seeded("fit-matrix-\(state)").0
        }
        defer { model.endTestTake() }
        if state == "reading" {
            model.readAloud.mockVoice?.install(msPerUnit: 60_000, failAtUnit: nil)
            await model.readAloud(ReadAloudRequest(kind: .transcript))
            await waitUntil { model.readAloud.state == .reading }
        }
        let hosted = host(model, width: 1720)
        defer { hosted.close() }
        for _ in 0..<6 { ToolbarSweepTests.pump(0.05) }
        let narrowing = Array(stride(from: 1720, through: 920, by: -20))
        for width in narrowing + narrowing.reversed() {
            resize(hosted, to: CGFloat(width))
            let tier = model.toolbarFit.tier
            #expect(overflowed(hosted).isEmpty, "\(state) at \(width) pt, tier \(tier) needs \(model.toolbarFit.table?.threshold(tier) ?? 0): \(overflowed(hosted))")
        }
        await model.stopReading()
    }

    @Test("a take asks for the capsule's drawn width and the toolbar's margin, whatever its clock reads, in English and Italian", arguments: ["en", "it"])
    func takeAsksForWhatTheCapsuleDraws(language: String) throws {
        let bundle = try #require(Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)))
        let audio = try tempWAV("fit-capsule")
        defer { try? FileManager.default.removeItem(at: audio) }
        for seconds in [30.0, 700, 3725] {
            for (paused, meter) in [(false, true), (false, false), (true, false)] {
                let model = makeRecordingModel("fit-capsule")
                model.installTestTake(source: .microphone, liveSource: StubSource(url: audio), startedAt: Date(timeIntervalSinceNow: -seconds))
                if paused { model.updateSession(of: model.recording?.takeID) { $0.pause(at: Date()) } }
                defer { model.endTestTake() }
                let session = try #require(model.recording)
                let face = SessionCapsuleFace(take: session, showsMeter: meter, isOnScreen: false, showStage: {}, resume: {}, stop: { _ in })
                    .environment(model)
                    .environment(\.locale, Locale(identifier: language))
                let hosted = HostedWindow(face, width: 400, height: 80)
                defer { hosted.close() }
                let elements = HostedAccessibility.elements(in: hosted.window)
                let time = try #require(elements.first { $0.identifier?.hasSuffix("Toolbar.Button.SessionTime") == true })
                let stop = try #require(elements.first { $0.identifier?.hasSuffix("Toolbar.Button.SessionStop") == true })
                let drawn = stop.frame.maxX - time.frame.minX
                let take = ToolbarFitKey.Take(session, at: Date(), bundle: bundle)
                let asked = ToolbarFitTable.capsule(take, showsMeter: meter, textWidth: ToolbarFitModel.measure, clockWidth: ToolbarFitModel.measureClock)
                let margin = ToolbarItemWidth.capsuleMargin
                #expect(asked - drawn >= margin && asked - drawn < margin + 3, "\(language) \(take) meter \(meter): asks \(asked) for \(drawn) drawn")
            }
        }
    }

    @Test("the table is rebuilt once as a running take's clock gains a digit, not on every tick")
    func clockDigitRebuildsTheTable() async throws {
        let audio = try tempWAV("fit-clock")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeRecordingModel("fit-clock")
        model.libraryLoaded = true
        model.transcript = EntryWindowTestSupport.transcript(texts: ["a take runs behind this transcript"], speakers: [])
        model.phase = .ready
        model.installTestTake(source: .microphone, liveSource: StubSource(url: audio), startedAt: Date(timeIntervalSinceNow: -595))
        defer { model.endTestTake() }
        model.route = .transcript
        let hosted = host(model, width: 1720)
        defer { hosted.close() }
        for _ in 0..<6 { ToolbarSweepTests.pump(0.05) }
        let fit = model.toolbarFit
        #expect(fit.table?.key.take?.clock == "0:00")
        let builds = fit.tableBuilds
        let turned = await waitUntil(timeoutMs: 10_000) { fit.table?.key.take?.clock == "00:00" }
        #expect(turned)
        await settle(for: .seconds(2.5))
        #expect(fit.tableBuilds == builds + 1)
    }

    @Test("with the sidebar hidden the traffic lights and the toggle are counted, so nothing folds at the minimum width")
    func sidebarHidden() async throws {
        let (model, _) = try await seeded("fit-sidebar")
        model.mainSidebar.userSet(.detailOnly)
        let hosted = host(model, width: MainWindowLayout.minimumWidth)
        defer { hosted.close() }
        for width in [1100.0, 1000.0, MainWindowLayout.minimumWidth] { resize(hosted, to: width) }
        for _ in 0..<6 { ToolbarSweepTests.pump(0.05) }
        #expect(overflowed(hosted).isEmpty, "\(overflowed(hosted))")
    }

    @Test("the menu the reading item shares with the read button holds the voice, the translation and the current segment")
    func sharedReadMenu() async throws {
        let (model, _) = try await seeded("fit-menu")
        model.transcript?.translation = TranscriptTranslation(targetLanguage: "it", segments: [0: "Uno due"], createdAt: Date(), provider: "test")
        model.readAloud.mockVoice?.install(msPerUnit: 60_000, failAtUnit: nil)
        await model.readAloud(ReadAloudRequest(kind: .transcript))
        await waitUntil { model.readAloud.state == .reading }
        #expect(model.readingIsOfShownEntry)
        let hosted = HostedWindow(ReadAloudMenuItems(kind: .transcript, forReadingItem: true).environment(model), width: 420, height: 320)
        defer { hosted.close() }
        let all = ids(hosted)
        for leaf in ["Toolbar.Transcript.MenuItem.ChooseVoice", "Translation.Button.ReadAloud", "Toolbar.Transcript.MenuItem.ReadFromCurrentSegment"] {
            #expect(all.contains { $0.hasSuffix(leaf) }, "\(leaf) missing from \(all)")
        }
        await model.stopReading()
    }
}
