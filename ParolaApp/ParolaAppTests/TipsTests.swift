import AppKit
import Foundation
import SwiftUI
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("One-time tips")
struct TipsTests {
    @MainActor
    private final class MemoryStore: TipStore {
        var ledger: TipLedger
        private(set) var saves = 0

        init(_ ledger: TipLedger = TipLedger()) {
            self.ledger = ledger
        }

        func load() -> TipLedger { ledger }

        func save(_ ledger: TipLedger) {
            self.ledger = ledger
            saves += 1
        }
    }

    @MainActor
    private final class Moment {
        var now: Date
        var situation = TipSituation()

        init(_ now: Date) {
            self.now = now
        }

        func advance(hours: Double) {
            now = now.addingTimeInterval(hours * 3600)
        }
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    /// 1 December 2026, 10:00 UTC.
    private static let morning = Date(timeIntervalSince1970: 1_796_119_200)

    /// A ledger whose first day was yesterday, so the first-day rule holds nothing back.
    private static func pastTheFirstDay() -> MemoryStore {
        MemoryStore(TipLedger(firstDay: morning.addingTimeInterval(-86_400)))
    }

    private func center(
        _ store: MemoryStore, _ moment: Moment, suppressed: Bool = false, grace: Duration = .seconds(2)
    ) -> TipCenter {
        let center = TipCenter(
            store: store, suppressed: suppressed, rules: TipRules(calendar: Self.calendar),
            now: { moment.now }, appearanceGrace: grace, situation: { _ in moment.situation }
        )
        center.windowActive(true)
        return center
    }

    private func nextVisit(_ center: TipCenter) {
        center.windowActive(false)
        center.windowActive(true)
    }

    @Test("each tip comes up once: closed, it never comes back, on a later visit or day")
    func onceOnly() {
        let store = Self.pastTheFirstDay()
        let moment = Moment(Self.morning)
        let tips = center(store, moment)

        #expect(tips.offer(.copyTime) == .show)
        #expect(tips.current == .copyTime)
        tips.shown(.copyTime)
        #expect(store.ledger.seen == [.copyTime])
        #expect(store.ledger.lastShown == Self.morning)

        tips.close(.copyTime)
        #expect(tips.current == nil)
        moment.advance(hours: 24)
        nextVisit(tips)
        #expect(tips.offer(.copyTime) == .never)
        #expect(tips.offer(.libraryGrid) == .show, "another tip still can")
    }

    @Test("one tip per window visit: the next waits for the window to come back to the front")
    func onePerVisit() {
        let store = Self.pastTheFirstDay()
        let moment = Moment(Self.morning)
        let tips = center(store, moment)
        #expect(tips.offer(.muteMicrophone) == .show)
        #expect(tips.offer(.markerLabels) == .notNow, "one is up")
        tips.shown(.muteMicrophone)
        tips.close(.muteMicrophone)

        moment.advance(hours: 24)
        #expect(tips.offer(.markerLabels) == .notNow, "a new day, but the same visit")
        nextVisit(tips)
        #expect(tips.offer(.markerLabels) == .show)
    }

    @Test("a new tip at most once a day, by the calendar day")
    func dailyLimit() {
        let store = Self.pastTheFirstDay()
        let moment = Moment(Self.morning)
        let tips = center(store, moment)
        #expect(tips.offer(.libraryGrid) == .show)
        tips.shown(.libraryGrid)
        tips.close(.libraryGrid)

        moment.advance(hours: 6)
        nextVisit(tips)
        #expect(tips.offer(.copyTime) == .notNow, "16:00, the same day")
        #expect(store.ledger.seen == [.libraryGrid])

        moment.advance(hours: 17)
        nextVisit(tips)
        #expect(tips.offer(.copyTime) == .show, "9:00 the next day")
    }

    @Test("a tip counts as seen only once its popover is on screen")
    func seenWhenShown() {
        let store = Self.pastTheFirstDay()
        let moment = Moment(Self.morning)
        let tips = center(store, moment)

        #expect(tips.offer(.libraryGrid) == .show)
        #expect(store.ledger.seen.isEmpty, "asked for, not on screen")
        #expect(store.ledger.lastShown == nil)
        #expect(store.saves == 0)

        tips.shown(.libraryGrid)
        tips.shown(.libraryGrid)
        #expect(store.ledger.seen == [.libraryGrid])
        #expect(store.ledger.lastShown == Self.morning)
        #expect(store.saves == 1)
    }

    @Test("a popover that never came up is taken back: the ledger is untouched and the tip can be asked for again")
    func withdrawnWhenNeverShown() {
        let store = Self.pastTheFirstDay()
        let moment = Moment(Self.morning)
        let tips = center(store, moment)
        let before = store.ledger

        #expect(tips.offer(.libraryGrid) == .show)
        #expect(tips.offer(.copyTime) == .notNow, "one is waiting to appear")
        #expect(tips.withdrawUnseen(.libraryGrid))
        #expect(tips.current == nil)
        #expect(store.ledger == before)

        #expect(tips.offer(.libraryGrid) == .show)
        tips.shown(.libraryGrid)
        #expect(!tips.withdrawUnseen(.libraryGrid), "one that is on screen stays")
        #expect(tips.current == .libraryGrid)
    }

    @Test("a popover built and closed before it reached the screen leaves the ledger alone and is asked for again in the same visit")
    func closedUnseen() {
        let store = Self.pastTheFirstDay()
        let moment = Moment(Self.morning)
        let tips = center(store, moment)
        #expect(tips.offer(.copyTime) == .show)
        tips.close(.copyTime)
        tips.shown(.copyTime)
        #expect(store.ledger.seen.isEmpty)
        #expect(store.ledger.lastShown == nil)
        #expect(store.saves == 0)

        #expect(tips.offer(.copyTime) == .show, "same visit, same day")
        tips.shown(.copyTime)
        #expect(store.ledger.seen == [.copyTime])
        #expect(store.saves == 1)
        tips.close(.copyTime)
        #expect(tips.offer(.libraryGrid) == .notNow, "one tip a visit once one was seen")
    }

    @Test("a tip closed after it was on screen stays seen and is not asked for again")
    func closedAfterSeen() async {
        let store = Self.pastTheFirstDay()
        let moment = Moment(Self.morning)
        let tips = center(store, moment, grace: .milliseconds(100))
        let appearance = Task { @MainActor in
            while tips.current == nil { await Task.yield() }
            tips.shown(.libraryGrid)
            tips.close(.libraryGrid)
        }
        await tips.watch(.libraryGrid)
        await appearance.value
        #expect(tips.current == nil)
        #expect(store.ledger.seen == [.libraryGrid])
        #expect(store.saves == 1)
    }

    @Test("watching asks again after a popover that was built and closed, and records the try that reaches the screen")
    func watchRecordsTheTryThatShows() async {
        let store = Self.pastTheFirstDay()
        let moment = Moment(Self.morning)
        let tips = center(store, moment, grace: .milliseconds(100))
        let appearance = Task { @MainActor in
            while tips.current == nil { await Task.yield() }
            tips.close(.libraryGrid)
            while tips.current == nil { await Task.yield() }
            #expect(store.saves == 0, "the first popover never reported the screen")
            tips.shown(.libraryGrid)
        }
        await tips.watch(.libraryGrid)
        await appearance.value
        #expect(tips.current == .libraryGrid)
        #expect(store.ledger.seen == [.libraryGrid])
        #expect(store.saves == 1)
    }

    @Test("watching asks again after a popover that stays away, and gives up after three tries without writing the ledger")
    func watchRetriesThenStops() async {
        let store = Self.pastTheFirstDay()
        let moment = Moment(Self.morning)
        let tips = center(store, moment, grace: .milliseconds(5))
        let before = store.ledger

        await tips.watch(.libraryGrid)
        #expect(tips.current == nil)
        #expect(store.ledger == before)
        #expect(store.saves == 0)
    }

    @Test("watching leaves the tip up once its popover appears, and the ledger has it")
    func watchKeepsAShownTip() async {
        let store = Self.pastTheFirstDay()
        let moment = Moment(Self.morning)
        let tips = center(store, moment, grace: .milliseconds(200))

        let appearance = Task { @MainActor in
            while tips.current == nil { await Task.yield() }
            tips.shown(.libraryGrid)
        }
        await tips.watch(.libraryGrid)
        await appearance.value
        #expect(tips.current == .libraryGrid)
        #expect(store.ledger.seen == [.libraryGrid])
    }

    @Test("none on the first day: a new window records the day, and later ones keep it")
    func noneOnTheFirstDay() {
        let store = MemoryStore()
        let moment = Moment(Self.morning)
        let tips = center(store, moment)
        #expect(store.ledger.firstDay == Self.morning)
        #expect(tips.offer(.speakerBand) == .notNow)

        moment.advance(hours: 15)
        let later = center(store, moment)
        #expect(store.ledger.firstDay == Self.morning, "a second window doesn't move the first day")
        #expect(later.offer(.speakerBand) == .show, "past midnight")
    }

    @Test("a recording's first ten seconds hold every tip, then the tip comes up")
    func recordingDelay() {
        let store = Self.pastTheFirstDay()
        let moment = Moment(Self.morning)
        let tips = center(store, moment)

        moment.situation.recordingElapsed = 0
        #expect(tips.offer(.muteMicrophone) == .after(10))
        moment.situation.recordingElapsed = 3
        #expect(tips.offer(.muteMicrophone) == .after(7))
        #expect(store.ledger.seen.isEmpty)
        moment.situation.recordingElapsed = 10
        #expect(tips.offer(.muteMicrophone) == .show)
    }

    @Test("held tips wait out the same delay in a fixed order, so a recording's three never race")
    func heldTipsKeepTheirOrder() {
        let order = [TipID.muteMicrophone, .markerLabels, .takeMicrophone].map(TipCenter.stagger)
        #expect(order == order.sorted())
        #expect(Set(order).count == 3)
    }

    @Test("the introduction, a sheet, a dictation or a window behind another hold every tip and leave the ledger alone")
    func introductionAndSheets() {
        let store = Self.pastTheFirstDay()
        let moment = Moment(Self.morning)
        let tips = center(store, moment)
        let before = store.ledger

        for hold in [\TipSituation.introductionUp, \.sheetUp, \.dictating] {
            moment.situation = TipSituation()
            moment.situation[keyPath: hold] = true
            #expect(tips.offer(.copyTime) == .notNow)
        }
        moment.situation = TipSituation()
        tips.windowActive(false)
        #expect(tips.offer(.copyTime) == .notNow, "a window behind another")
        #expect(store.ledger == before)
        #expect(tips.current == nil)

        tips.windowActive(true)
        #expect(tips.offer(.copyTime) == .show)
    }

    @Test("Show tips off holds every tip; switched on, they come again")
    func switchOff() {
        let store = Self.pastTheFirstDay()
        let moment = Moment(Self.morning)
        let tips = center(store, moment)
        moment.situation.showsTips = false
        #expect(tips.offer(.libraryGrid) == .notNow)
        #expect(store.ledger.seen.isEmpty)

        moment.situation.showsTips = true
        #expect(tips.offer(.libraryGrid) == .show)
    }

    @Test("Show Tips Again brings every tip back, one a day, keeps the first day and turns the switch on")
    func showAgain() {
        let first = Self.morning.addingTimeInterval(-86_400)
        let store = MemoryStore(TipLedger(seen: Set(TipID.allCases), lastShown: Self.morning, firstDay: first))
        let moment = Moment(Self.morning)
        let tips = center(store, moment)
        #expect(tips.offer(.copyTime) == .never)

        store.showAgain()
        #expect(store.ledger == TipLedger(firstDay: first))
        nextVisit(tips)
        #expect(tips.offer(.copyTime) == .show)

        let defaults = temporaryDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("tips-again"))
        let saved = DefaultsTipStore(defaults: defaults)
        saved.save(TipLedger(seen: [.libraryGrid], lastShown: Self.morning, firstDay: first))
        defaults.set(false, for: .showTips)
        model.showTipsAgain()
        #expect(saved.load() == TipLedger(firstDay: first))
        #expect(defaults.bool(.showTips))
    }

    @Test("the bridge reads the ledger and presses Show Tips Again")
    func bridgeReadsTheLedgerAndShowsTipsAgain() async throws {
        let defaults = temporaryDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("tips-bridge"))
        let first = Self.morning.addingTimeInterval(-86_400)
        DefaultsTipStore(defaults: defaults).save(TipLedger(seen: [.libraryGrid, .copyTime], lastShown: Self.morning, firstDay: first))
        defaults.set(false, for: .showTips)
        let server = try ParolaAutomationServer(model: model)
        let context = AutomationContext(model: model, server: server)
        let commands = Dictionary(uniqueKeysWithValues: server.settingsCommands().map { ($0.name, $0) })
        func run(_ name: String) async throws -> [String: AutomationValue] {
            let command = try #require(commands[name])
            guard case .object(let fields) = try await command.handler(try command.validate(AutomationArgs([:])), context) else {
                throw AutomationError.precondition("\(name) did not reply with an object")
            }
            return fields
        }

        let before = try await run("getTips")
        #expect(before["seen"] == .array([.string("copyTime"), .string("libraryGrid")]))
        #expect(before["showTips"] == .bool(false))
        #expect(before["suppressed"] == .bool(true), "this process is a test host")
        #expect(before["lastShown"] == .double(Self.morning.timeIntervalSince1970))
        #expect(before["firstDay"] == .double(first.timeIntervalSince1970))

        let after = try await run("showTipsAgain")
        #expect(after["seen"] == .array([]))
        #expect(after["lastShown"] == .null)
        #expect(after["firstDay"] == .double(first.timeIntervalSince1970))
        #expect(after["showTips"] == .bool(true))
        withExtendedLifetime(server) {}
    }

    @Test("using a feature settles its tip: one that is up closes, one not shown yet never comes")
    func usingTheFeature() {
        let store = Self.pastTheFirstDay()
        let moment = Moment(Self.morning)
        let tips = center(store, moment)
        #expect(tips.offer(.takeMicrophone) == .show)
        tips.noteUsed(.takeMicrophone)
        #expect(tips.current == nil)

        tips.noteUsed(.speakerBand)
        moment.advance(hours: 24)
        nextVisit(tips)
        #expect(tips.offer(.speakerBand) == .never)
        #expect(store.ledger.seen == [.takeMicrophone, .speakerBand])
    }

    @Test("test mode and the unit-test host show no tips unless a test asks, and a held-back window writes nothing")
    func testMode() {
        #expect(TipCenter.suppressesTips(mode: .test, environment: [:], arguments: ["Parola", "--test-mode"]))
        #expect(!TipCenter.suppressesTips(mode: .test, environment: [:], arguments: ["Parola", "--test-mode", "--show-tips"]))
        #expect(TipCenter.suppressesTips(mode: .normal, environment: ["XCTestConfigurationFilePath": "/tmp/x"], arguments: []))
        #expect(!TipCenter.suppressesTips(mode: .normal, environment: [:], arguments: []))
        #expect(TipCenter.suppressesTips(mode: .normal), "this process is a test host")

        let store = MemoryStore()
        let moment = Moment(Self.morning)
        let tips = center(store, moment, suppressed: true)
        moment.advance(hours: 48)
        #expect(tips.offer(.copyTime) == .never)
        tips.noteUsed(.copyTime)
        #expect(store.saves == 0)

        let defaults = temporaryDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("tips-test-host"))
        model.noteTipUsed(.copyTime)
        #expect(defaults.object(forKey: DefaultsTipStore.key) == nil)
    }

    @Test("the ledger round-trips through one key of the app's defaults, which a backup leaves out")
    func ledgerInDefaults() {
        let defaults = temporaryDefaults()
        let store = DefaultsTipStore(defaults: defaults)
        #expect(store.load() == TipLedger())
        let ledger = TipLedger(seen: [.copyTime, .speakerBand], lastShown: Self.morning, firstDay: Self.morning.addingTimeInterval(-86_400))
        store.save(ledger)
        #expect(store.load() == ledger)
        #expect(!SettingsExportService.exportPayload(defaults: defaults).keys.contains(DefaultsTipStore.key))
    }

    @Test("the model's half of the moment: the switch, the introduction, dictation and no recording")
    func modelSituation() {
        let defaults = temporaryDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("tips-situation"))
        #expect(model.tipSituation(at: Self.morning) == TipSituation())
        defaults.set(false, for: .showTips)
        #expect(!model.tipSituation(at: Self.morning).showsTips)
    }

    private struct HostedLibrary {
        let model: AppModel
        let tips: TipCenter
        let window: NSWindow
        let store: MemoryStore
    }

    private func hostLibrary(width: CGFloat = 940) async -> HostedLibrary {
        let store = Self.pastTheFirstDay()
        let moment = Moment(Self.morning)
        let tips = TipCenter(
            store: store, suppressed: false, rules: TipRules(calendar: Self.calendar),
            now: { moment.now }, appearanceGrace: .seconds(60), situation: { _ in moment.situation }
        )
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("tips-library"))
        await model.libraryRefreshTask?.value
        model.libraryEntries = (0..<3).map { index in
            let manifest = ParolaDocument.Manifest(
                createdAt: Self.morning.addingTimeInterval(-Double(index) * 3600),
                originalAudioName: "take-\(index).m4a", title: "Take \(index)", modelName: "stub", language: "en"
            )
            let id = String(format: "%04d-tips", index)
            return LibraryEntry(id: id, bundleURL: URL(fileURLWithPath: "/tmp/TipsTests/\(id).parola"), manifest: manifest)
        }
        model.route = .transcript
        let host = NSHostingView(rootView: ContentRoutes().environment(model).environment(tips))
        let window = NSWindow(
            contentRect: NSRect(x: -12_000, y: -12_000, width: width, height: 760), styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.contentView = host
        window.orderFront(nil)
        return HostedLibrary(model: model, tips: tips, window: window, store: store)
    }

    private func closeLibrary(_ hosted: HostedLibrary) {
        hosted.window.orderOut(nil)
        hosted.window.contentView = nil
    }

    private func tableCount(in hosted: HostedLibrary) -> Int {
        func count(_ view: NSView) -> Int {
            (view is NSTableView ? 1 : 0) + view.subviews.reduce(0) { $0 + count($1) }
        }
        return hosted.window.contentView.map(count) ?? 0
    }

    private func pump(_ hosted: HostedLibrary, upTo seconds: Double, until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            hosted.window.contentView?.layoutSubtreeIfNeeded()
            hosted.window.displayIfNeeded()
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return condition()
    }

    private func search(_ ids: [LibraryEntry.ID]?, in model: AppModel) {
        model.searchQuery = ids == nil ? "" : "take"
        model.searchMatches = Dictionary(uniqueKeysWithValues: (ids ?? []).map {
            ($0, LibrarySearchIndex.Match(entryID: $0, score: 1, matchCount: 1, snippet: "take"))
        })
        model.searchRanking = ids
    }

    @Test("the layout picker's tip comes up on an open Library window")
    func layoutTipOnTheBrowseList() async {
        let hosted = await hostLibrary()
        defer { closeLibrary(hosted) }
        hosted.tips.windowActive(true)
        let offered = await pump(hosted, upTo: 20) { hosted.tips.current == .libraryGrid }
        #expect(offered, "the picker's anchor never asked for its tip")
    }

    @Test("the layout picker's tip stays away while a query covers the browse list, and comes up when the cover lifts")
    func layoutTipWaitsOutASearch() async {
        let hosted = await hostLibrary()
        defer { closeLibrary(hosted) }
        let browsing = await pump(hosted, upTo: 20) { tableCount(in: hosted) >= 1 }
        #expect(browsing, "the browse list never showed")
        let ids = hosted.model.libraryEntries.map(\.id)
        search([ids[0]], in: hosted.model)
        let covered = await pump(hosted, upTo: 20) { tableCount(in: hosted) >= 2 }
        #expect(covered, "the results never covered the list")

        hosted.tips.windowActive(true)
        let offered = await pump(hosted, upTo: 1.5) { hosted.tips.current != nil }
        #expect(!offered, "the tip was offered over a covered picker")
        #expect(hosted.store.ledger.seen.isEmpty)

        search(nil, in: hosted.model)
        let lifted = await pump(hosted, upTo: 20) { hosted.tips.current == .libraryGrid }
        #expect(lifted, "the tip never came once the cover lifted")
    }

    private func layoutPickerShown(in hosted: HostedLibrary) -> Bool {
        HostedAccessibility.elements(in: hosted.window.contentView ?? NSView()).contains { $0.identifier?.hasSuffix("Picker.LibraryLayout") == true }
    }

    private func sortMenuShown(in hosted: HostedLibrary) -> Bool {
        HostedAccessibility.elements(in: hosted.window.contentView ?? NSView()).contains { $0.identifier?.contains("Menu.Sort") == true }
    }

    @Test("a wide header shows the layout picker; a narrow one moves Grid into More and shows none")
    func pickerFoldsAway() async {
        let wide = await hostLibrary()
        defer { closeLibrary(wide) }
        let shown = await pump(wide, upTo: 20) { layoutPickerShown(in: wide) }
        #expect(shown, "the wide header never showed the picker")

        let narrow = await hostLibrary(width: 440)
        defer { closeLibrary(narrow) }
        let laidOut = await pump(narrow, upTo: 20) { sortMenuShown(in: narrow) }
        #expect(laidOut, "the narrow header never laid out")
        _ = await pump(narrow, upTo: 0.5) { false }
        #expect(!layoutPickerShown(in: narrow), "the header did not fold the picker away")
    }

    @Test("a header too narrow for the picker offers its tip for nothing: the copies that only measure carry no anchor")
    func foldedHeaderOffersNoLayoutTip() async {
        let hosted = await hostLibrary(width: 440)
        defer { closeLibrary(hosted) }
        let laidOut = await pump(hosted, upTo: 20) { sortMenuShown(in: hosted) }
        #expect(laidOut, "the header never laid out")
        _ = await pump(hosted, upTo: 0.5) { false }
        #expect(!layoutPickerShown(in: hosted), "the header did not fold the picker away")

        hosted.tips.windowActive(true)
        let offered = await pump(hosted, upTo: 1.5) { hosted.tips.current != nil }
        #expect(!offered, "the tip was offered with no picker on screen")
        #expect(hosted.store.ledger.seen.isEmpty)
    }
}
