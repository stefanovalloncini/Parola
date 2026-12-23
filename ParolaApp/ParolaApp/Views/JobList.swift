import SwiftUI
import ParolaCore

struct JobListSection: Identifiable {
    let id: String
    let title: LocalizedStringKey
    let jobs: [BatchJob]
}

enum JobListLayout {
    static let inProgressID = "inProgress"

    /// `statuses` is an order, not a set: In Progress lists the running job first whatever the sort picked.
    private static var layout: [(id: String, title: LocalizedStringKey, statuses: [BatchJob.Status])] {
        [
            (inProgressID, "Queue.Section.InProgress", [.transcribing, .pending]),
            ("failed", "Queue.Section.Failed", [.failed]),
            ("cancelled", "Queue.Section.Cancelled", [.cancelled]),
            ("completed", "Queue.Section.Completed", [.done]),
        ]
    }

    static func sections(
        buckets: BatchJobBuckets, query: String, sort: QueueView.SortOption, sizes: [URL: Int]
    ) -> [JobListSection] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return layout.compactMap { section in
            let jobs = section.statuses.flatMap { sorted(matching(buckets.rows($0), query: query), by: sort, sizes: sizes) }
            return jobs.isEmpty ? nil : JobListSection(id: section.id, title: section.title, jobs: jobs)
        }
    }

    static func matching(_ jobs: [BatchJob], query: String) -> [BatchJob] {
        guard !query.isEmpty else { return jobs }
        return jobs.filter { $0.listName.localizedCaseInsensitiveContains(query) }
    }

    /// Jobs append oldest-first, so the queue's own order is the order they were added, and the order they run.
    static func sorted(_ jobs: [BatchJob], by sort: QueueView.SortOption, sizes: [URL: Int]) -> [BatchJob] {
        switch sort {
        case .queueOrder:
            return jobs
        case .newestFirst:
            return jobs.reversed()
        case .nameAscending:
            return jobs.sorted { $0.listName.localizedCaseInsensitiveCompare($1.listName) == .orderedAscending }
        case .nameDescending:
            return jobs.sorted { $0.listName.localizedCaseInsensitiveCompare($1.listName) == .orderedDescending }
        case .largestFirst:
            return jobs.sorted { (sizes[$0.url] ?? 0) > (sizes[$1.url] ?? 0) }
        }
    }

    /// Only the waiting rows move, and only while the list shows them in the order they run.
    static func allowsReorder(sort: QueueView.SortOption, query: String) -> Bool {
        sort == .queueOrder && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// The Queue's rows by state, with the page's own top as the first row so it scrolls away with them.
struct JobList<Top: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let sections: [JobListSection]
    private let rowIDs: [BatchJob.ID]
    @Binding var selection: Set<BatchJob.ID>
    let canReorder: Bool
    let cancelAll: () -> Void
    /// Set while the page's own title has scrolled out of sight, so the toolbar can carry a compact one.
    @Binding var titleScrolledAway: Bool
    let top: Top
    @State private var hover = RowHover()

    init(
        sections: [JobListSection],
        selection: Binding<Set<BatchJob.ID>>,
        canReorder: Bool,
        cancelAll: @escaping () -> Void,
        titleScrolledAway: Binding<Bool>,
        @ViewBuilder top: () -> Top
    ) {
        self.sections = sections
        rowIDs = sections.flatMap { $0.jobs.map(\.id) }
        _selection = selection
        self.canReorder = canReorder
        self.cancelAll = cancelAll
        _titleScrolledAway = titleScrolledAway
        self.top = top()
    }

    /// The page title is gone once the list has moved about as far as the title is tall.
    private static var titleScrollThreshold: CGFloat { 56 }

    private static var gutter: EdgeInsets {
        EdgeInsets(top: 0, leading: DS.Spacing.small, bottom: 0, trailing: DS.Spacing.small)
    }

    var body: some View {
        List(selection: $selection) {
            top
                .listRowInsets(Self.gutter)
                .listRowSeparator(.hidden)
                .selectionDisabled()
            ForEach(sections) { section in
                title(of: section)
                rows(of: section)
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .environment(hover)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top > Self.titleScrollThreshold
        } action: { _, scrolledAway in
            titleScrolledAway = scrolledAway
        }
        .readingColumn()
        .headerBandSource()
        .tint(DS.Color.accentFill)
        .animation(reduceMotion ? nil : DS.Motion.listRows, value: rowIDs)
        .onDeleteCommand { model.deleteBatchJobs(selection) }
        .contextMenu(forSelectionType: BatchJob.ID.self) { ids in
            QueueRowMenu(model: model, ids: ids, cancelAll: cancelAll)
        } primaryAction: { ids in
            model.openOrRetryBatchJobs(ids)
        }
    }

    /// A plain row, not a pinned header: a pinned one would draw AppKit's own hairline under the header band's.
    private func title(of section: JobListSection) -> some View {
        SectionCaption(section.title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, DS.Spacing.large)
            .listRowInsets(Self.gutter)
            .listRowSeparator(.hidden)
            .selectionDisabled()
    }

    @ViewBuilder
    private func rows(of section: JobListSection) -> some View {
        if canReorder, section.id == JobListLayout.inProgressID {
            ForEach(section.jobs.filter { $0.status == .transcribing }) { jobRow($0, in: section) }
            ForEach(section.jobs.filter { $0.status == .pending }) { jobRow($0, in: section) }
                .onMove { source, destination in model.reorderPendingBatchJobs(from: source, to: destination) }
        } else {
            ForEach(section.jobs) { jobRow($0, in: section) }
        }
    }

    private func jobRow(_ job: BatchJob, in section: JobListSection) -> some View {
        JobRow(
            job: job, isSelected: selection.contains(job.id), endsGroup: job.id == section.jobs.last?.id, cancel: .oneJob(status: job.status),
            exports: job.status == .done ? model.batchExports[job.id] : nil, serviceName: model.batchJobServiceName(job.id),
            serviceHelp: model.batchJobServiceHelp(job.id), choices: model.batchJobChoices[job.id]
        )
            .equatable()
            .modifier(QueueRowAccessibility(model: model, jobID: job.id, cancelAll: cancelAll))
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .onDrag {
                guard case .done = job.status else { return NSItemProvider() }
                let exports = (model.batchExports[job.id]?.written ?? [])
                    .filter { FileManager.default.fileExists(atPath: $0.path) }
                return QueueView.dragProvider(for: exports.first ?? job.url)
            }
    }
}
