import Charts
import SwiftUI
import ParolaCore

struct ActivityChart: View {
    typealias Bucket = LibraryStatistics.ActivityBucket

    let activity: LibraryStatistics.Activity
    let caption: String

    static let height: CGFloat = 160
    static let axisStripHeight: CGFloat = 18

    @State private var hovered: Date?
    private let calendar = Calendar.current

    private var buckets: [Bucket] { activity.buckets }

    var body: some View {
        let hovered = hoveredBucket
        return Chart {
            ForEach(buckets) { bucket in
                if bucket.entries > 0 {
                    BarMark(
                        x: .value("Date", bucket.start, unit: unit),
                        y: .value("Minutes", bucket.audioSeconds / 60),
                        width: barWidth
                    )
                    .foregroundStyle(bucket.id == hovered?.id ? DS.Color.accentInk : DS.Color.accent)
                    .clipShape(Self.barShape)
                    .accessibilityLabel(Text(verbatim: cardLabel(for: bucket.start)))
                    .accessibilityValue(Text(verbatim: StatisticsCopy.activity(entries: bucket.entries, audioSeconds: bucket.audioSeconds)))
                }
            }
            if let hovered {
                RuleMark(x: .value("Date", hovered.start, unit: unit))
                    .foregroundStyle(DS.Palette.divider)
                    .annotation(
                        position: .top,
                        spacing: DS.Spacing.tight,
                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                    ) {
                        card(for: hovered)
                    }
            }
        }
        .chartXSelection(value: snappedSelection)
        // Room for half of the last label, which is centred on the last bucket.
        .chartXScale(domain: domain, range: .plotDimension(endPadding: DS.Spacing.medium))
        .chartYScale(domain: 0...axis.top)
        .chartXAxis(.hidden)
        .chartPlotStyle { $0.padding(.bottom, Self.axisStripHeight) }
        .chartOverlay { proxy in xLabels(proxy).accessibilityHidden(true) }
        .chartYAxis { yAxis }
        .frame(height: Self.height)
        .accessibilityLabel(Text("Activity"))
        .accessibilityValue(caption)
        .axLeaf("Chart.Activity")
    }

    private var axis: ActivityAxis {
        ActivityAxis(maxMinutes: buckets.map { $0.audioSeconds / 60 }.max() ?? 0)
    }

    private var unit: Calendar.Component { activity.step.component }

    private var domain: ClosedRange<Date> {
        guard let first = buckets.first?.start, let last = buckets.last?.start else {
            let now = Date()
            return now...now
        }
        return first...(calendar.date(byAdding: unit, value: 1, to: last) ?? last)
    }

    private var hoveredBucket: Bucket? {
        guard let hovered, let bucket = Self.bucket(at: hovered, in: buckets), bucket.start <= Date() else { return nil }
        return bucket
    }

    static func bucket(at date: Date, in buckets: [Bucket]) -> Bucket? {
        buckets.last { $0.start <= date }
    }

    /// What to store for a pointer position: nil while it stays in the bucket already selected.
    static func selectionWrite(for raw: Date?, current: Date?, in buckets: [Bucket]) -> SelectionWrite? {
        let snapped = raw.flatMap { bucket(at: $0, in: buckets) }?.start
        return snapped == current ? nil : SelectionWrite(value: snapped)
    }

    struct SelectionWrite {
        let value: Date?
    }

    private var snappedSelection: Binding<Date?> {
        Binding(
            get: { hovered },
            set: { raw in
                if let write = Self.selectionWrite(for: raw, current: hovered, in: buckets) { hovered = write.value }
            }
        )
    }

    /// Rounded at the data end and square on the baseline it grows from.
    private static let barShape = UnevenRoundedRectangle(
        topLeadingRadius: barRadius, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: barRadius,
        style: .continuous
    )
    private static let barRadius: CGFloat = 4
    private static let wideBarWidth: CGFloat = 24
    /// Up to this many bars have room for a label each, in slots so wide that a full one would read as a block.
    private static let roomyCount = 12

    private var isRoomy: Bool { buckets.count <= Self.roomyCount }

    private var barWidth: MarkDimension {
        isRoomy ? .fixed(Self.wideBarWidth) : .ratio(0.7)
    }

    /// A month's days are labelled week by week from the first; months and years are counted back from the last, so now is on the axis.
    private var labelledDates: [Date] {
        let every = isRoomy ? 1 : unit == .day ? 7 : (buckets.count + 5) / 6
        return buckets.enumerated().compactMap { offset, bucket in
            (unit == .day ? offset : buckets.count - 1 - offset) % every == 0 ? middle(of: bucket) : nil
        }
    }

    private func middle(of bucket: Bucket) -> Date {
        guard let end = calendar.date(byAdding: unit, value: 1, to: bucket.start) else { return bucket.start }
        return bucket.start.addingTimeInterval(end.timeIntervalSince(bucket.start) / 2)
    }

    private func axisLabel(for date: Date) -> String {
        switch activity.step {
        case .day: return isRoomy ? AppFormat.weekday(date) : AppFormat.dayAndMonth(date)
        case .month: return isRoomy ? AppFormat.month(date) : AppFormat.monthAndYear(date)
        case .year: return AppFormat.year(date)
        }
    }

    private func cardLabel(for date: Date) -> String {
        switch activity.step {
        case .day: return AppFormat.dayAndMonth(date)
        case .month: return AppFormat.monthAndYear(date)
        case .year: return AppFormat.year(date)
        }
    }

    /// Drawn by hand under the plot: an `AxisValueLabel` starts at its mark instead of centring on it, whatever its anchor.
    private func xLabels(_ proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            if let frame = proxy.plotFrame {
                let plot = geometry[frame]
                ForEach(labelledDates, id: \.self) { date in
                    if let x = proxy.position(forX: date) {
                        Text(axisLabel(for: date))
                            .font(DS.Font.caption)
                            .foregroundStyle(DS.Color.secondaryText)
                            .fixedSize()
                            .position(x: plot.minX + x, y: plot.maxY + Self.axisStripHeight / 2)
                    }
                }
            }
        }
    }

    private var yAxis: some AxisContent {
        AxisMarks(position: .leading, values: axis.ticks) { value in
            AxisGridLine().foregroundStyle(DS.Palette.divider)
            if let minutes = value.as(Double.self), minutes > 0 {
                AxisValueLabel {
                    Text(axis.label(minutes))
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.secondaryText)
                }
            }
        }
    }

    private func card(for bucket: Bucket) -> some View {
        Text(StatisticsCopy.bucket(
            label: cardLabel(for: bucket.start), entries: bucket.entries, audioSeconds: bucket.audioSeconds
        ))
        .font(DS.Font.secondary)
        .foregroundStyle(DS.Color.primaryText)
        .padding(.horizontal, DS.Spacing.small)
        .padding(.vertical, DS.Spacing.tight)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                .fill(DS.Palette.surfaceElevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                .strokeBorder(DS.Palette.divider, lineWidth: 1)
        )
    }
}

/// The chart's y axis: a baseline and up to three gridlines above it, all in one unit picked from the tallest bar.
struct ActivityAxis: Equatable {
    enum Unit: Equatable {
        case minutes
        case hours
    }

    let unit: Unit
    /// In minutes, ascending from zero; the last one is the top of the chart.
    let ticks: [Double]

    private static let minuteSteps: [Double] = [1, 2, 5, 10, 15, 20, 30, 60]
    private static let hourSteps: [Double] = [1, 1.5, 2, 3, 5]
    private static let hoursFrom = 180.0
    private static let emptyChartMinutes = 60.0
    private static let gridlines = 3.0

    init(maxMinutes: Double) {
        let max = maxMinutes.isFinite && maxMinutes > 0 ? maxMinutes : Self.emptyChartMinutes
        let unit: Unit = max < Self.hoursFrom ? .minutes : .hours
        let step = Self.step(covering: max, unit: unit)
        let count = Int((max / step).rounded(.up))
        self.unit = unit
        ticks = (0...count).map { Double($0) * step }
    }

    var top: Double { ticks.last ?? 0 }

    func label(_ minutes: Double, bundle: Bundle = .main, locale: Locale = AppFormat.locale) -> String {
        switch unit {
        case .minutes:
            let count = Int(minutes.rounded()).formatted(.number.locale(locale))
            return "\(count) \(String(localized: "min", bundle: bundle))"
        case .hours:
            let count = (minutes / 60).formatted(.number.precision(.fractionLength(0...1)).locale(locale))
            return "\(count) \(String(localized: "h", bundle: bundle))"
        }
    }

    private static func step(covering max: Double, unit: Unit) -> Double {
        let fits = { (step: Double) in (max / step).rounded(.up) <= gridlines }
        switch unit {
        case .minutes:
            return minuteSteps.first(where: fits) ?? 60
        case .hours:
            var scale = 60.0
            while true {
                if let step = hourSteps.map({ $0 * scale }).first(where: fits) { return step }
                scale *= 10
            }
        }
    }
}
