import AppKit
import ParolaCore
import SwiftUI

/// How much the toolbar has given up to fit the detail column, richest first.
enum ToolbarFit: Int, Comparable, CaseIterable, Sendable {
    case full
    case compactReading
    case minimalReading
    case noMeter
    case noNew
    case more
    case moreWithFormat
    case iconPicker
    case iconRecord
    case readFolded
    case menuPicker

    static func < (lhs: ToolbarFit, rhs: ToolbarFit) -> Bool { lhs.rawValue < rhs.rawValue }

    var richer: ToolbarFit? { Self(rawValue: rawValue - 1) }
    var poorer: ToolbarFit? { Self(rawValue: rawValue + 1) }

    var readingLayout: NowReadingLayout {
        switch self {
        case .full: .full
        case .compactReading: .compact
        default: .minimal
        }
    }

    var showsNewButton: Bool { self < .noNew }
    var foldsAskAndShare: Bool { self >= .more }
    var foldsFormat: Bool { self >= .moreWithFormat }
    var iconPicker: Bool { self >= .iconPicker }
    var iconRecord: Bool { self >= .iconRecord }
    var foldsReadAloud: Bool { self >= .readFolded }
    var menuPicker: Bool { self >= .menuPicker }
    var showsMeter: Bool { self < .noMeter }
}

/// What decides the widths: the language, the features, and whether a reading sits in the toolbar.
struct ToolbarFitKey: Hashable, Sendable {
    enum Reading: Hashable, Sendable {
        case none
        case failed
        case active(sourceTitle: String, replacesReadButton: Bool)
    }

    /// The take capsule as wide as it draws: its clock with every digit a 0, as the digits all draw one width, so the key changes only when the clock gains one; and its buttons' titles.
    struct Take: Hashable, Sendable {
        var isPaused: Bool
        var clock: String
        var buttonTitles: [String]
    }

    var language: String
    var paneTitles: [String]
    var readButtonDrawn: Bool
    var take: Take?
    var sidebarHidden: Bool
    var hasRecord: Bool
    var recordOffersModes: Bool
    var hasAskAI: Bool
    var recordTitle: String
    var searchActive: Bool
    var reading: Reading
    /// The transcript's name when the toolbar may carry it once the page title has scrolled away.
    var compactTitle: String?
    /// The info column is open: it takes its own width off the detail, and the search field sits over it.
    var columnShown = false

    @MainActor
    static func current(for model: AppModel) -> ToolbarFitKey {
        let features = model.features
        let reading: Reading
        switch NowReadingLayout.resolve(state: model.readAloud.state, takeActive: model.recordingActive, fit: .full) {
        case .hidden: reading = .none
        case .failed: reading = .failed
        case .full, .compact, .minimal:
            reading = .active(
                sourceTitle: model.readAloud.identity.map(NowReadingControl.sourceTitle(of:)) ?? "",
                replacesReadButton: model.readingIsOfShownEntry
            )
        }
        let take: Take?
        if let running = model.recording, running.isRunning, model.recordingCountdown == nil, SessionCapsule.shows(on: model) {
            take = Take(running, at: Date())
        } else {
            take = nil
        }
        return ToolbarFitKey(
            language: Bundle.main.preferredLocalizations.first ?? "en",
            paneTitles: model.offeredPaneModes.count > 1 ? model.offeredPaneModes.map(TranscriptPanePicker.label) : [],
            readButtonDrawn: model.transcriptPaneMode.readKind != nil,
            take: take,
            sidebarHidden: model.mainSidebar.visibility == .detailOnly,
            hasRecord: RecordControl.primarySource(features: features) != nil,
            recordOffersModes: RecordControl.offersModes(features: features, detectedMeetingApp: RecordControl.detectedMeetingApp(for: model)),
            hasAskAI: features.isEnabled(.ai),
            recordTitle: String(localized: "Record"),
            searchActive: model.toolbarFit.searchActive,
            reading: reading,
            compactTitle: model.runIsOnScreen ? RunHeading.name(of: model)
                : model.transcriptToolbarShows ? TranscriptTitleBlock.parts(of: model.transcriptHeaderTitle).name : nil,
            columnShown: model.infoColumnShown
        )
    }
}

extension ToolbarFitKey.Take {
    init(_ session: RecordingSession, at date: Date, bundle: Bundle = .main) {
        isPaused = session.isPaused
        // Half a second ahead, so a schedule entry that lands a hair before the digit turns still counts it.
        clock = String(TakeRemote.clock(for: session, now: date.addingTimeInterval(0.5)).map { $0.isWholeNumber ? "0" : $0 })
        if session.isPaused {
            buttonTitles = [String(localized: "Resume", bundle: bundle), String(localized: "Stop", bundle: bundle)]
        } else {
            buttonTitles = [session.isArming ? String(localized: "Cancel", bundle: bundle) : String(localized: "Stop", bundle: bundle)]
        }
    }
}

/// The moments a recording take's clock gains a digit, at 10 minutes, an hour and 10 hours: the only times the capsule widens by itself.
struct ClockGrowthSchedule: TimelineSchedule {
    static let turns: [TimeInterval] = [600, 3600, 36_000]

    let origin: Date?

    init(take: RecordingSession?) {
        origin = take?.state == .recording ? take?.clockOrigin : nil
    }

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> [Date] {
        let turns = origin.map { origin in Self.turns.map(origin.addingTimeInterval) } ?? []
        return [startDate] + turns.filter { $0 > startDate }
    }
}

/// The widths the transcript toolbar's items take; text widths come from the key, the rest were measured in the running toolbar.
enum ToolbarItemWidth {
    static let back: CGFloat = 44
    static let format: CGFloat = 40
    static let readAloud: CGFloat = 70
    static let ask: CGFloat = 40
    static let share: CGFloat = 37
    static let more: CGFloat = 40
    static let new: CGFloat = 46
    static let inspector: CGFloat = 40
    static let search: CGFloat = 44
    static let searchExpanded: CGFloat = 200
    static let searchFieldMinimum: CGFloat = 180
    static let breathingGap: CGFloat = 24
    static let recordNewGap: CGFloat = 7
    static let spacers: CGFloat = 9
    static let edges: CGFloat = 15
    static let segmentPadding: CGFloat = 21
    static let segmentedFrame: CGFloat = 1
    static let iconSegment: CGFloat = 44
    static let menuPicker: CGFloat = 46
    static let recordChrome: CGFloat = 72
    static let recordChevron: CGFloat = 16
    static let iconRecord: CGFloat = 62
    static let readingFullChrome: CGFloat = 225
    static let readingCompact: CGFloat = 106
    static let readingMinimal: CGFloat = 77
    static let readingFailed: CGFloat = 40
    static let capsuleChrome: CGFloat = 63
    static let capsuleMeter: CGFloat = 67
    static let capsulePausedChrome: CGFloat = 85
    /// What the toolbar asks beyond the capsule's drawn width, found by narrowing a 1x window a point at a time.
    static let capsuleMargin: CGFloat = 2
    static let leadingChrome: CGFloat = 132
    static let searchSpare: CGFloat = 125
    static let columnCredit: CGFloat = 8
}

/// The detail-column width each tier needs, and the rule that turns a width into a tier.
struct ToolbarFitTable: Equatable, Sendable {
    static let hysteresis: CGFloat = 8

    static let compactTitleMaxWidth: CGFloat = 260
    static let spareStep: CGFloat = 24

    let key: ToolbarFitKey
    let thresholds: [CGFloat]
    let titleWidth: CGFloat

    static func make(
        key: ToolbarFitKey,
        textWidth: (String) -> CGFloat,
        clockWidth: (String) -> CGFloat = ToolbarFitModel.measureClock,
        headingWidth: (String) -> CGFloat = ToolbarFitModel.measureHeading
    ) -> ToolbarFitTable {
        ToolbarFitTable(
            key: key,
            thresholds: ToolbarFit.allCases.map { required(for: $0, key: key, textWidth: textWidth, clockWidth: clockWidth) },
            titleWidth: key.compactTitle.map { min(headingWidth($0).rounded(.up), compactTitleMaxWidth) } ?? 0
        )
    }

    /// Whether the compact title fits in what the tier leaves free, with a breathing gap beside it.
    func titleFits(width: CGFloat, tier: ToolbarFit) -> Bool {
        key.compactTitle != nil && width >= threshold(tier) + titleWidth + ToolbarItemWidth.breathingGap
    }

    static func required(
        for tier: ToolbarFit, key: ToolbarFitKey, textWidth: (String) -> CGFloat, clockWidth: (String) -> CGFloat
    ) -> CGFloat {
        typealias W = ToolbarItemWidth
        var total = (key.sidebarHidden ? W.leadingChrome : 0) + W.back + W.inspector + W.spacers + W.edges
        if !key.columnShown { total += searchTerm(for: tier, key: key) }

        if !key.paneTitles.isEmpty {
            let segments = CGFloat(key.paneTitles.count)
            let widest = (key.paneTitles.map(textWidth).max() ?? 0).rounded(.up)
            if tier.menuPicker {
                total += W.menuPicker
            } else {
                total += W.segmentedFrame + segments * (tier.iconPicker ? W.iconSegment : widest + W.segmentPadding)
            }
        }
        var readButton = key.readButtonDrawn
        if case .active(_, true) = key.reading { readButton = false }
        if readButton, !tier.foldsReadAloud { total += W.readAloud }
        if tier.foldsAskAndShare {
            total += W.more
        } else {
            total += W.share + (key.hasAskAI ? W.ask : 0)
        }
        if !tier.foldsFormat { total += W.format }
        if tier.showsNewButton { total += W.new + (key.hasRecord ? W.recordNewGap : 0) }
        if let take = key.take {
            total += capsule(take, showsMeter: tier.showsMeter, textWidth: textWidth, clockWidth: clockWidth)
        } else if key.hasRecord {
            if tier.iconRecord {
                total += W.iconRecord
            } else {
                total += W.recordChrome + textWidth(key.recordTitle).rounded(.up) - (key.recordOffersModes ? 0 : W.recordChevron)
            }
        }
        switch key.reading {
        case .none: break
        case .failed: total += W.readingFailed
        case .active(let title, _):
            switch tier {
            case .full: total += W.readingFullChrome + textWidth(title).rounded(.up) + W.searchSpare
            case .compactReading: total += W.readingCompact
            default: total += W.readingMinimal
            }
        }
        return total.rounded(.up)
    }

    /// Each text rounded up to a whole point, as a 1x screen draws it; Retina rounds to half points and draws the capsule narrower.
    static func capsule(
        _ take: ToolbarFitKey.Take, showsMeter: Bool, textWidth: (String) -> CGFloat, clockWidth: (String) -> CGFloat
    ) -> CGFloat {
        typealias W = ToolbarItemWidth
        let chrome = take.isPaused ? W.capsulePausedChrome : W.capsuleChrome + (showsMeter ? W.capsuleMeter : 0)
        return take.buttonTitles.reduce(chrome + W.capsuleMargin + clockWidth(take.clock).rounded(.up)) { $0 + textWidth($1).rounded(.up) }
    }

    /// The search field is the first thing to give way, so + shows only while the open field and a gap fit beside it; the tiers without + take it as the icon the system collapses it to.
    static func searchTerm(for tier: ToolbarFit, key: ToolbarFitKey) -> CGFloat {
        typealias W = ToolbarItemWidth
        let resting = tier.showsNewButton ? W.searchFieldMinimum + W.breathingGap : W.search
        return key.searchActive ? max(resting, W.searchExpanded) : resting
    }

    func threshold(_ tier: ToolbarFit) -> CGFloat { thresholds[tier.rawValue] }

    /// What the content items leave over beside the info column, in steps and short of a gap, so the cluster ends before the divider without a flexible spacer.
    func spare(width: CGFloat, tier: ToolbarFit) -> CGFloat {
        guard key.columnShown, tier.poorer != nil else { return 0 }
        let free = width - threshold(tier) - ToolbarItemWidth.breathingGap + ToolbarItemWidth.columnCredit
        return max(0, (free / Self.spareStep).rounded(.down) * Self.spareStep)
    }

    /// The reading for the whole detail column's width; an info column this table counts takes its share first.
    func reading(detailWidth: CGFloat, from current: ToolbarFit) -> ToolbarFitReading {
        let width = detailWidth - (key.columnShown ? MainWindowLayout.inspectorWidth : 0)
        let tier = resolve(width: width, from: current)
        return ToolbarFitReading(tier: tier, titleFits: titleFits(width: width, tier: tier), spare: spare(width: width, tier: tier))
    }

    /// The tier for `width`, staying on `current` until the width clears a boundary by `hysteresis`.
    func resolve(width: CGFloat, from current: ToolbarFit) -> ToolbarFit {
        var tier = current
        while let richer = tier.richer, width >= threshold(richer) + Self.hysteresis { tier = richer }
        while let poorer = tier.poorer, width < threshold(tier) { tier = poorer }
        return tier
    }
}

@MainActor
@Observable
final class ToolbarFitModel {
    private(set) var tier: ToolbarFit = .full
    private(set) var table: ToolbarFitTable?
    private(set) var searchActive = false
    private(set) var titleFits = false
    private(set) var spare: CGFloat = 0
    @ObservationIgnored private(set) var tableBuilds = 0
    @ObservationIgnored private(set) var held: ToolbarFitReading?
    @ObservationIgnored private var tableIsNew = true
    @ObservationIgnored private var detailWidth: CGFloat?

    /// A new table reads the last width at once, against itself: a reading the old table made would count the info column as the old key did.
    /// While `holding` it waits to unfold like any other reading, or the info column folding away mid-drag would unfold items in the same frame.
    func setKey(_ key: ToolbarFitKey, holding: Bool = false) {
        guard table?.key != key else { return }
        tableBuilds += 1
        let table = ToolbarFitTable.make(key: key, textWidth: Self.measure)
        self.table = table
        guard let detailWidth else {
            tableIsNew = true
            return
        }
        tableIsNew = false
        apply(table.reading(detailWidth: detailWidth, from: tier), holding: holding)
    }

    func measure(detailWidth: CGFloat, holding: Bool) {
        self.detailWidth = detailWidth
        if let table { apply(table.reading(detailWidth: detailWidth, from: tier), holding: holding) }
    }

    /// While `holding`, what would add items (a richer tier, the compact title) waits for `settle()`, since each change rebuilds every toolbar item; folds land at once so nothing spills over, and so does a new table's first reading.
    func apply(_ reading: ToolbarFitReading, holding: Bool) {
        let waits = holding && !tableIsNew
        tableIsNew = false
        if !waits || reading.tier > tier { setTier(reading.tier) }
        if !waits || !reading.titleFits { setTitleFits(reading.titleFits) }
        setSpare(reading.spare)
        held = reading.tier != tier || reading.titleFits != titleFits ? reading : nil
    }

    func settle() {
        if let held { apply(held, holding: false) }
    }

    var current: ToolbarFitReading {
        ToolbarFitReading(tier: tier, titleFits: titleFits, spare: spare)
    }

    func setSearchActive(_ active: Bool) {
        if searchActive != active { searchActive = active }
    }

    func setTier(_ newValue: ToolbarFit) {
        if tier != newValue { tier = newValue }
    }

    func setSpare(_ newValue: CGFloat) {
        if spare != newValue { spare = newValue }
    }

    func setTitleFits(_ newValue: Bool) {
        if titleFits != newValue { titleFits = newValue }
    }

    static func measure(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]).width
    }

    /// The capsule's clock face, `DS.Font.takeTimerCompact`: medium, rounded, with digits of one width.
    nonisolated static func measureClock(_ text: String) -> CGFloat {
        let medium = NSFont.systemFont(ofSize: 13, weight: .medium)
        let rounded = medium.fontDescriptor.withDesign(.rounded) ?? medium.fontDescriptor
        let digits = rounded.addingAttributes([.featureSettings: [[
            NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
            NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
        ]]])
        let font = NSFont(descriptor: digits, size: 13) ?? medium
        return (text as NSString).size(withAttributes: [.font: font]).width
    }

    nonisolated static func measureHeading(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold)]).width
    }
}

struct ToolbarFitReading: Equatable {
    var tier: ToolbarFit
    var titleFits: Bool
    var spare: CGFloat
}

/// Reports the detail column's width to the fit model, which turns it into a tier and whether the compact title fits; while a window is dragged to size only folds land before the drag ends.
struct ToolbarFitProbe: View {
    @Environment(AppModel.self) private var model
    @State private var relayout = WindowRelayout()

    var body: some View {
        let _ = BodyProbe.hit("ToolbarFitProbe", model)
        let fit = model.toolbarFit
        TimelineView(ClockGrowthSchedule(take: model.recording)) { _ in
            let key = ToolbarFitKey.current(for: model)
            Color.clear
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .global)
                } action: { frame in
                    if model.fitsMainWindow(frame) { relayoutOnChange(of: fit) { fit.measure(detailWidth: frame.width, holding: LiveResize.isActive) } }
                }
                .onChange(of: key, initial: true) { _, newKey in relayoutOnChange(of: fit) { fit.setKey(newKey, holding: LiveResize.isActive) } }
                .onReceive(LiveResize.didEnd) { _ in relayoutOnChange(of: fit) { fit.settle() } }
        }
        .background(WindowRelayoutView(relayout: relayout))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// SwiftUI hands NSToolbar the items a fit change makes only while the window lays out, so a change made late in a layout pass can wait for a layout a still window never runs.
    private func relayoutOnChange(of fit: ToolbarFitModel, _ change: () -> Void) {
        let before = fit.current
        change()
        if fit.current != before { relayout.request() }
    }
}

/// Lays the window holding its view out again on a later turn of the run loop, once however often it is asked before then.
@MainActor
private final class WindowRelayout {
    weak var view: NSView?
    private var requested = false

    /// On the run loop rather than the main queue, so it also lands while code already running on the main queue spins the loop.
    func request() {
        guard !requested else { return }
        requested = true
        let loop = CFRunLoopGetMain()
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            MainActor.assumeIsolated { self?.layOut() }
        }
        CFRunLoopWakeUp(loop)
    }

    private func layOut() {
        requested = false
        guard let content = view?.window?.contentView else { return }
        content.needsLayout = true
        content.layoutSubtreeIfNeeded()
    }
}

private struct WindowRelayoutView: NSViewRepresentable {
    let relayout: WindowRelayout

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        relayout.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        relayout.view = view
    }
}
