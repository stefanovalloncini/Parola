import SwiftUI
import ParolaCore

struct StatisticsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stats: LibraryStatistics?
    @State private var dictation: [LibraryStatistics.Span: LibraryStatistics.Dictation]
    @State private var activityRange: ActivityRange = .days30
    @State private var recordValueWidth: CGFloat?
    @State private var titleInToolbar = false
    private let now: () -> Date
    private let calendar: Calendar
    private let names: SourceAppNameCache

    /// The page title is gone once the page has moved about as far as the title is tall.
    private static let titleScrollThreshold: CGFloat = 56

    /// Seeded only by tests, which also fix the clock and the app names; in the app the `.task` fills it on the first pass.
    init(
        stats: LibraryStatistics? = nil,
        dictation: [LibraryStatistics.Span: LibraryStatistics.Dictation] = [:],
        now: @escaping () -> Date = Date.init,
        calendar: Calendar = .current,
        names: SourceAppNameCache = .shared
    ) {
        _stats = State(initialValue: stats)
        _dictation = State(initialValue: dictation)
        self.now = now
        self.calendar = calendar
        self.names = names
    }

    static func dictation(
        in entries: [LibraryEntry],
        now: Date = Date(),
        calendar: Calendar = .current,
        names: SourceAppNameCache = .shared
    ) -> [LibraryStatistics.Span: LibraryStatistics.Dictation] {
        Dictionary(uniqueKeysWithValues: LibraryStatistics.Span.allCases.map { span in
            (span, LibraryStatistics.Dictation.compute(
                entries: entries, span: span, now: now, calendar: calendar, appName: names.name(for:)
            ))
        })
    }

    var body: some View {
        Group {
            switch StatisticsPageState(libraryIsEmpty: model.libraryEntries.isEmpty, stats: stats) {
            case .empty:
                VStack(spacing: 0) {
                    header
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
            case .summary(let stats):
                summary(stats)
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
            let entries = model.libraryEntries
            let today = now()
            dictation = Self.dictation(in: entries, now: today, calendar: calendar, names: names)
            stats = LibraryStatistics.compute(entries: entries, now: today, calendar: calendar)
        }
        .axBranch("Statistics")
    }

    private var header: some View {
        PageHeader(title: "Statistics") {
            EmptyView()
        }
    }

    private func summary(_ stats: LibraryStatistics) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.top, DS.Layout.pageHeaderTop)
                VStack(alignment: .leading, spacing: DS.Spacing.xlarge) {
                    StatisticsTiles(stats: stats)
                    activity(stats)
                    if StatisticsDictationBand.shows(stats) {
                        StatisticsSection("Dictation") {
                            StatisticsDictationBand(summary: dictation[activityRange.span] ?? .none, range: activityRange)
                        }
                        .transaction { $0.animation = nil }
                        .axBranch("Dictation")
                    }
                    kinds(stats)
                    models(stats)
                    records(stats)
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

    private func activity(_ stats: LibraryStatistics) -> some View {
        let buckets = activityRange == .days30 ? stats.dailyActivity : stats.monthlyActivity
        let caption = StatisticsCopy.activity(
            range: activityRange,
            entries: buckets.reduce(0) { $0 + $1.entries },
            audioSeconds: buckets.reduce(0) { $0 + $1.audioSeconds }
        )
        return VStack(alignment: .leading, spacing: DS.Spacing.regular) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                    SectionCaption("Activity")
                    Text(caption)
                        .font(DS.Font.secondaryDigits)
                        .foregroundStyle(DS.Color.secondaryText)
                        .axLeaf(activityRange == .days30 ? "Text.Last30Days" : "Text.Last12Months")
                }
                Spacer(minLength: DS.Spacing.regular)
                Picker(selection: rangeSelection) {
                    Text("30 Days").tag(ActivityRange.days30)
                    Text("12 Months").tag(ActivityRange.months12)
                } label: {
                    Text("Activity")
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .labelsHidden()
                .fixedSize()
                .axLeaf("Picker.ActivityRange")
            }
            ActivityChart(buckets: buckets, range: activityRange, caption: caption)
        }
    }

    private func kinds(_ stats: LibraryStatistics) -> some View {
        StatisticsSection("By Kind") {
            KindBreakdown(counts: visibleCategories(stats).map { ($0, stats.totals.count($0)) })
        }
    }

    private func models(_ stats: LibraryStatistics) -> some View {
        StatisticsSection("By Model") {
            if !stats.perModel.isEmpty {
                StatisticsModelTable(rows: stats.perModel)
            }
            if let timing = StatisticsCopy.timing(stats.timed) {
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
                            showsAITitle: model.showAITitles,
                            open: { model.loadEntry($0) },
                            valueWidth: recordValueWidth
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

    private var rangeSelection: Binding<ActivityRange> {
        Binding(
            get: { activityRange },
            set: { range in withAnimation(reduceMotion ? nil : DS.Motion.route) { activityRange = range } }
        )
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

/// What the page draws; nothing at all before `compute` has run, so the empty state can't flash on a full library.
enum StatisticsPageState: Equatable {
    case empty
    case waiting
    case summary(LibraryStatistics)

    init(libraryIsEmpty: Bool, stats: LibraryStatistics?) {
        if libraryIsEmpty {
            self = .empty
        } else if let stats {
            self = .summary(stats)
        } else {
            self = .waiting
        }
    }
}
