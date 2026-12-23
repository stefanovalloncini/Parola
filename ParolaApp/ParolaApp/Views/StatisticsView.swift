import SwiftUI
import ParolaCore

struct StatisticsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var numbers: StatisticsNumbers?
    @State private var period: LibraryStatistics.Period
    @State private var recordValueWidth: CGFloat?
    @State private var titleInToolbar = false
    private let now: () -> Date
    private let calendar: Calendar
    private let names: SourceAppNameCache

    /// The page title is gone once the page has moved about as far as the title is tall.
    private static let titleScrollThreshold: CGFloat = 56

    /// Kept while the app runs, so the page comes back as it was left; a launch starts from the whole library.
    private static var lastPeriod = LibraryStatistics.Period.all

    /// Seeded only by tests, which also fix the clock and the app names; in the app the `.task` fills it on the first pass.
    init(
        numbers: StatisticsNumbers? = nil,
        now: @escaping () -> Date = Date.init,
        calendar: Calendar = .current,
        names: SourceAppNameCache = .shared
    ) {
        _numbers = State(initialValue: numbers)
        _period = State(initialValue: numbers?.period ?? Self.lastPeriod)
        self.now = now
        self.calendar = calendar
        self.names = names
    }

    var body: some View {
        Group {
            switch StatisticsPageState(libraryIsEmpty: model.libraryEntries.isEmpty, numbers: numbers) {
            case .empty:
                VStack(spacing: 0) {
                    PageHeader(title: "Statistics") { EmptyView() }
                        .readingColumnMargins()
                        .padding(.top, DS.Layout.pageHeaderTop)
                    EmptyStateView(
                        systemImage: "chart.xyaxis.line",
                        title: "No Statistics Yet",
                        message: "Transcripts you record or open appear here."
                    ) {
                        Button("Open Files…") { model.presentOpenPanel() }
                            .buttonStyle(DSPillButtonStyle(kind: .primary))
                            .axLeaf("Empty.Button.OpenFiles")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            case .summary(let numbers):
                summary(numbers)
            case .waiting:
                VStack(spacing: 0) {
                    header
                        .readingColumnMargins()
                        .padding(.top, DS.Layout.pageHeaderTop)
                    Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DS.Palette.page)
        .headerBandPage()
        .toolbar {
            ToolbarItem(placement: .principal) {
                CompactPageTitle(title: String(localized: "Statistics"), count: nil, isShown: $titleInToolbar, hidden: false)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .task(id: model.libraryVersion) {
            numbers = count(period)
        }
        .axBranch("Statistics")
    }

    private var header: some View {
        PageHeader(title: "Statistics") {
            Picker(selection: periodSelection) {
                Text("Week").tag(LibraryStatistics.Period.week)
                Text("Month").tag(LibraryStatistics.Period.month)
                Text("Year").tag(LibraryStatistics.Period.year)
                Text("Statistics.Period.All").tag(LibraryStatistics.Period.all)
            } label: {
                Text("Period")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Count this week, this month, this year or everything")
            .axLeaf("Picker.Period")
        }
    }

    private func summary(_ numbers: StatisticsNumbers) -> some View {
        let stats = numbers.stats
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.top, DS.Layout.pageHeaderTop)
                VStack(alignment: .leading, spacing: DS.Spacing.xlarge) {
                    if stats.isEmpty {
                        Text(StatisticsCopy.nothingTranscribed(in: numbers.period))
                            .font(DS.Font.body)
                            .foregroundStyle(DS.Color.secondaryText)
                            .axLeaf("Text.NothingInPeriod")
                    } else {
                        StatisticsTiles(stats: stats)
                        activity(numbers)
                        if numbers.libraryHasDictations {
                            StatisticsSection("Dictation") {
                                StatisticsDictationBand(summary: numbers.dictation, period: numbers.period)
                            }
                            .axBranch("Dictation")
                        }
                        kinds(stats)
                        models(numbers)
                        records(stats)
                    }
                }
                .padding(.horizontal, DS.Spacing.large)
                .padding(.top, DS.Spacing.regular)
                .padding(.bottom, DS.Spacing.xlarge)
            }
            .readingColumnMargins()
        }
        .headerBandSource()
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top > Self.titleScrollThreshold
        } action: { _, scrolledAway in
            titleInToolbar = scrolledAway
        }
    }

    private func activity(_ numbers: StatisticsNumbers) -> some View {
        StatisticsSection("Activity") {
            ActivityChart(
                activity: numbers.activity,
                caption: StatisticsCopy.activity(
                    entries: numbers.stats.totals.entries, audioSeconds: numbers.stats.totals.audioSeconds
                )
            )
            .padding(.top, DS.Spacing.tight)
        }
    }

    private func kinds(_ stats: LibraryStatistics) -> some View {
        StatisticsSection("By Kind") {
            KindBreakdown(counts: visibleCategories(stats).map { ($0, stats.totals.count($0)) })
        }
    }

    private func models(_ numbers: StatisticsNumbers) -> some View {
        let stats = numbers.stats
        return StatisticsSection("By Model") {
            if !stats.perModel.isEmpty {
                StatisticsModelTable(rows: stats.perModel)
            }
            if let timing = StatisticsCopy.timing(stats.timed, in: numbers.period) {
                Text(timing)
                    .font(DS.Font.secondaryDigits)
                    .foregroundStyle(DS.Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .axLeaf("Text.Coverage")
            }
        }
    }

    @ViewBuilder
    private func records(_ stats: LibraryStatistics) -> some View {
        let records = StatisticsRecord.records(from: stats, entry: model.libraryEntry(id:))
        if !records.isEmpty {
            StatisticsSection("Records") {
                VStack(spacing: 0) {
                    ForEach(records) { record in
                        RecordRow(
                            record: record,
                            showsAITitle: model.settings.showAITitles,
                            open: { model.loadEntry($0) },
                            valueWidth: recordValueWidth,
                            showsHairline: record.id != records.last?.id
                        )
                    }
                }
                .padding(.horizontal, -DS.Spacing.small)
                .background(alignment: .leading) {
                    // The widest value sets the column, so a long one is never cut and the titles still line up.
                    ZStack {
                        ForEach(records) { RecordRow.valueText($0.value) }
                    }
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { recordValueWidth = $0 }
                }
            }
        }
    }

    private var periodSelection: Binding<LibraryStatistics.Period> {
        Binding(
            get: { period },
            set: { chosen in
                Self.lastPeriod = chosen
                withAnimation(reduceMotion ? nil : DS.Motion.route) {
                    period = chosen
                    numbers = count(chosen)
                }
            }
        )
    }

    private func count(_ period: LibraryStatistics.Period) -> StatisticsNumbers {
        StatisticsNumbers.count(model.libraryEntries, period: period, now: now(), calendar: calendar, names: names)
    }

    private func visibleCategories(_ stats: LibraryStatistics) -> [EntryCategory] {
        EntryCategory.allCases.filter { category in
            switch category {
            case .transcription: return true
            case .meeting: return model.features.isEnabled(.meetings) || stats.totals.count(category) > 0
            case .dictation: return model.features.isEnabled(.dictation) || stats.totals.count(category) > 0
            }
        }
    }
}

/// A section's heading over its content, at the one spacing every section of the page uses.
struct StatisticsSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.regular) {
            SectionCaption(title)
            content
        }
    }
}

/// Everything the page draws for one period.
struct StatisticsNumbers: Equatable {
    let period: LibraryStatistics.Period
    let stats: LibraryStatistics
    let activity: LibraryStatistics.Activity
    let dictation: LibraryStatistics.Dictation
    /// The Dictation band belongs to people who dictate: a library without a single dictation never shows it.
    let libraryHasDictations: Bool

    @MainActor
    static func count(
        _ library: [LibraryEntry],
        period: LibraryStatistics.Period,
        now: Date = Date(),
        calendar: Calendar = .current,
        names: SourceAppNameCache = .shared
    ) -> StatisticsNumbers {
        let entries = period.entries(in: library, now: now, calendar: calendar)
        return StatisticsNumbers(
            period: period,
            stats: LibraryStatistics.compute(entries: entries, now: now, calendar: calendar),
            activity: LibraryStatistics.Activity.compute(entries: entries, period: period, now: now, calendar: calendar),
            dictation: LibraryStatistics.Dictation.compute(entries: entries, appName: names.name(for:)),
            libraryHasDictations: library.contains { $0.category == .dictation && $0.deletedAt == nil }
        )
    }
}

/// What the page draws; nothing at all before the first count, so the empty state can't flash on a full library.
enum StatisticsPageState: Equatable {
    case empty
    case waiting
    case summary(StatisticsNumbers)

    init(libraryIsEmpty: Bool, numbers: StatisticsNumbers?) {
        if libraryIsEmpty {
            self = .empty
        } else if let numbers {
            self = .summary(numbers)
        } else {
            self = .waiting
        }
    }
}
