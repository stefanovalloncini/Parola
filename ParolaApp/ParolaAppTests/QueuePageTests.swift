import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Queue page")
struct QueuePageTests {

    private func makeModel() -> AppModel {
        AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("queue-page"))
    }

    private static func job(_ name: String, _ status: BatchJob.Status = .pending) -> BatchJob {
        BatchJob(url: URL(fileURLWithPath: "/tmp/QueuePageTests/\(name).wav"), status: status)
    }

    @Test("the menu offers Move to Top only when it would change the line")
    func moveToTopIsOfferedWhenItMoves() {
        let line = [Self.job("a"), Self.job("b"), Self.job("c")]

        #expect(!QueueRowMenu.offersMoveToTop(selected: [line[0]], queue: line))
        #expect(!QueueRowMenu.offersMoveToTop(selected: [line[1], line[0]], queue: line))
        #expect(QueueRowMenu.offersMoveToTop(selected: [line[1]], queue: line))
        #expect(QueueRowMenu.offersMoveToTop(selected: [line[0], line[2]], queue: line))
        #expect(!QueueRowMenu.offersMoveToTop(selected: [], queue: line))
    }

    @Test("the header's Cancel All… is one press, and it only asks")
    func cancelAllOnlyAsks() throws {
        let model = makeModel()
        model.batchJobs = [Self.job("running", .transcribing), Self.job("waiting")]
        var asked = 0
        let hosted = HostedWindow(QueueCancelAllButton { asked += 1 }, width: 200, height: 60)
        defer { hosted.close() }

        #expect(HostedAccessibility.press(endingWith: "Toolbar.Button.CancelAll", in: hosted.host))

        #expect(asked == 1)
        #expect(model.batchJobs.map(\.status) == [.transcribing, .pending])
    }

    @Test("Clear Finished takes the finished rows and nothing else")
    func clearFinishedLeavesActiveWork() {
        let model = makeModel()
        let running = Self.job("running", .transcribing)
        let waiting = Self.job("waiting")
        model.batchJobs = [Self.job("done", .done), running, Self.job("failed", .failed), waiting, Self.job("cancelled", .cancelled)]

        model.clearFinishedBatchJobs()

        #expect(model.batchJobs.map(\.id) == [running.id, waiting.id])
        #expect(model.batchJobs.map(\.status) == [.transcribing, .pending])
    }

    @Test("Batch opens the Queue with its export pane shown")
    func batchOpensTheQueueWithThePane() {
        let model = makeModel()
        #expect(model.routeInspector == nil)
        #expect(!QueueInspectorVisibility.isShown(in: model.defaults))

        model.openBatch()

        #expect(model.route == .queue)
        #expect(model.routeInspector?.isShown == true)

        model.routeInspector?.toggle()
        #expect(model.routeInspector?.isShown == false)
    }

    @Test("the subtitle counts what is queued and what failed")
    func subtitleCountsFailures() {
        let english = Locale(identifier: "en_US")
        let jobs = [Self.job("a", .pending), Self.job("b", .failed), Self.job("c", .failed), Self.job("d", .done)]

        #expect(QueueCount.label(for: jobs, locale: english) == "1 in queue · 2 failed")
        #expect(QueueCount.label(for: [Self.job("a", .failed)], locale: english) == "1 file · 1 failed")
        #expect(QueueCount.label(for: [Self.job("a", .done), Self.job("b", .done)], locale: english) == "2 files")
    }

    @Test("rows move only while the list shows them in the order they run")
    func reorderNeedsQueueOrder() {
        #expect(JobListLayout.allowsReorder(sort: .queueOrder, query: ""))
        #expect(JobListLayout.allowsReorder(sort: .queueOrder, query: "  "))
        #expect(!JobListLayout.allowsReorder(sort: .queueOrder, query: "memo"))
        #expect(!JobListLayout.allowsReorder(sort: .newestFirst, query: ""))
    }

    @Test("a sort puts the running job first in its group, and failures ahead of cancelled files")
    func sectionsLeadWithTheRunningJob() {
        let jobs = [
            Self.job("waiting-a"), Self.job("running", .transcribing), Self.job("waiting-b"),
            Self.job("cancelled", .cancelled), Self.job("failed", .failed), Self.job("done", .done),
        ]

        let sections = JobListLayout.sections(buckets: BatchJobBuckets(jobs), query: "", sort: .newestFirst, sizes: [:])

        #expect(sections.map(\.id) == ["inProgress", "failed", "cancelled", "completed"])
        #expect(sections[0].jobs.map(\.url.lastPathComponent) == ["running.wav", "waiting-b.wav", "waiting-a.wav"])
    }
}
