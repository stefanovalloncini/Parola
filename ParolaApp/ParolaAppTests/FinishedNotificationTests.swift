import AppKit
import Foundation
import Testing
import UserNotifications
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
private final class RecordingGateway: NotificationCenterGateway {
    var posted: [UNNotificationRequest] = []

    func register(_ categories: [UNNotificationCategory], delegate: any UNUserNotificationCenterDelegate) {}
    func authorizationStatus() async -> UNAuthorizationStatus { .authorized }
    func requestAuthorization() async -> Bool { true }
    func post(_ request: UNNotificationRequest) { posted.append(request) }
    func withdraw(_ identifier: String) {}
}

@MainActor
@Suite("Finished notification", .serialized)
struct FinishedNotificationTests {
    enum Scenario: String, CaseIterable, CustomTestStringConvertible {
        case parolaInFront, underTheMinimum, atTheMinimum, batchUnderTheMinimum, cancelledBatch, settingOff
        var testDescription: String { rawValue }
        var posts: Bool { self == .atTheMinimum || self == .batchUnderTheMinimum }
    }

    private struct Rig {
        let model: AppModel
        let gateway: RecordingGateway
        let notifier: FinishedNotifier
    }

    private func rig(_ label: String, pasteboard: NSPasteboard = NSPasteboard.withUniqueName()) -> Rig {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(label))
        model.batchExportPresetIDs = []
        model.appIsActive = { false }
        let gateway = RecordingGateway()
        let notifier = FinishedNotifier(center: gateway, bringForward: { _ in }, pasteboard: { pasteboard })
        notifier.bind(model)
        return Rig(model: model, gateway: gateway, notifier: notifier)
    }

    private func transcript(seconds: Double) -> Transcript {
        Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "done")],
            language: "en", modelName: "stub", durationSeconds: seconds
        )
    }

    private func runBatch(_ rig: Rig, files: Int, cancelled: Bool) async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinishedNotificationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        var jobs: [BatchJob] = []
        for index in 0..<files {
            let url = scratch.appendingPathComponent("file\(index).wav")
            try Data("fake".utf8).write(to: url)
            jobs.append(BatchJob(url: url, status: .transcribing))
        }
        let leftover = BatchJob(url: scratch.appendingPathComponent("old.wav"), status: .done)
        rig.model.batchJobs = [leftover] + jobs
        for job in jobs {
            await rig.model.handleBatchEvent(.completed(jobID: job.id, transcript: transcript(seconds: 10)))
        }
        if cancelled { rig.model.cancelAllInFlightBatchJobs() }
        await rig.model.handleBatchEvent(.finished)
        await rig.model.awaitLandingSteps()
        rig.model.clearBatch()
    }

    @Test("the router keeps the meeting categories when the finished one registers, and sends each category to its own notifier")
    func routerKeepsEveryCategory() {
        let meeting = MeetingNotifier(center: RecordingGateway(), promptInView: { false })
        let finished = FinishedNotifier(center: RecordingGateway())
        var routes = NotificationRoutes()

        routes.register(MeetingNotifier.categories(), owner: meeting)
        routes.register([FinishedNotifier.category()], owner: finished)

        #expect(routes.categories.map(\.identifier) == [
            MeetingNotifier.categoryID, MeetingNotifier.startedCategoryID, MeetingNotifier.endedCategoryID, FinishedNotifier.categoryID,
        ])
        for id in [MeetingNotifier.categoryID, MeetingNotifier.startedCategoryID, MeetingNotifier.endedCategoryID] {
            #expect(routes.owner(ofCategory: id) as AnyObject? === meeting, "\(id) must still reach the meeting prompt")
        }
        #expect(routes.owner(ofCategory: FinishedNotifier.categoryID) as AnyObject? === finished)
        #expect(routes.owner(ofCategory: "app.parola.other") == nil)
    }

    @Test("a run posts only in the background, with the setting on, when it reaches the minimum; a batch posts once whatever its length", arguments: Scenario.allCases)
    func whenItPosts(_ scenario: Scenario) async throws {
        let rig = rig("finished-\(scenario.rawValue)")
        rig.model.notifyWhenFinished = scenario != .settingOff
        rig.model.appIsActive = { scenario == .parolaInFront }

        switch scenario {
        case .batchUnderTheMinimum, .cancelledBatch:
            try await runBatch(rig, files: 3, cancelled: scenario == .cancelledBatch)
        case .parolaInFront, .settingOff, .atTheMinimum, .underTheMinimum:
            let seconds: Double = scenario == .underTheMinimum ? 299 : scenario == .atTheMinimum ? 300 : 3_600
            rig.model.land(RunLanding(kind: .file, transcript: transcript(seconds: seconds), title: "Interview"))
            await rig.model.awaitLandingSteps()
        }
        await rig.notifier.settled()

        #expect(rig.gateway.posted.count == (scenario.posts ? 1 : 0))
        guard scenario.posts, let request = rig.gateway.posted.first else { return }
        let content = request.content
        #expect(content.categoryIdentifier == (scenario == .batchUnderTheMinimum ? FinishedNotifier.categoryID : FinishedNotifier.entryCategoryID))
        #expect(content.threadIdentifier == FinishedNotifier.threadID)
        #expect(content.sound == nil)
        if scenario == .batchUnderTheMinimum {
            #expect(content.title == "Batch finished")
            #expect(content.body == "3 files transcribed.")
            #expect(content.userInfo[FinishedNotifier.targetKey] as? String == FinishedRun.Target.queue.rawValue)
        } else {
            #expect(content.title == "Interview")
            #expect(content.body == LibraryRowFormat.duration(scenario == .atTheMinimum ? 300 : 3_600), "the length, and no words of the transcript")
        }
    }

    @Test("Open opens the entry the run made, not the one selected when the notification is clicked")
    func openOpensTheRunsOwnEntry() async throws {
        let rig = rig("finished-open")
        rig.model.land(RunLanding(kind: .file, transcript: transcript(seconds: 600), title: "First run"))
        await rig.model.awaitLandingSteps()
        rig.model.land(RunLanding(kind: .file, transcript: transcript(seconds: 600), title: "Second run"))
        await rig.model.awaitLandingSteps()
        let first = try #require(rig.model.libraryEntries.first { $0.manifest.title == "First run" })
        let second = try #require(rig.model.libraryEntries.first { $0.manifest.title == "Second run" })
        _ = try await rig.model.openEntry(second.id)
        #expect(rig.model.selectedEntryID == second.id)

        rig.notifier.respond(to: FinishedNotifier.openActionID, target: FinishedRun.Target.entry(first.id).rawValue)

        await waitUntil { rig.model.selectedEntryID == first.id }
        #expect(rig.model.selectedEntryID == first.id)
    }

    @Test("Copy takes the text of the entry the run made, and Retry opens that entry, whichever is selected when they are pressed")
    func copyAndRetryActOnTheRunsOwnEntry() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let rig = rig("finished-copy-retry", pasteboard: board)
        rig.model.land(RunLanding(kind: .file, transcript: transcript(seconds: 600), title: "First run"))
        await rig.model.awaitLandingSteps()
        rig.model.land(RunLanding(kind: .file, transcript: transcript(seconds: 600), title: "Second run"))
        await rig.model.awaitLandingSteps()
        let first = try #require(rig.model.libraryEntries.first { $0.manifest.title == "First run" })
        let second = try #require(rig.model.libraryEntries.first { $0.manifest.title == "Second run" })
        _ = try await rig.model.openEntry(second.id)
        let target = FinishedRun.Target.entry(first.id).rawValue

        rig.notifier.respond(to: FinishedNotifier.copyActionID, target: target)
        let copied = await waitUntil { board.string(forType: .string) == "done" }
        #expect(copied)
        #expect(rig.model.selectedEntryID == second.id, "Copy leaves the page alone")

        rig.notifier.respond(to: FinishedNotifier.retryActionID, target: target)
        let opened = await waitUntil { rig.model.selectedEntryID == first.id }
        #expect(opened)
        #expect(FinishedRun.failed(id: first.id, title: "First run").target == .entry(first.id))
    }

    @Test("a recording that failed says its audio is saved, with a sound, and a long one says its length and speakers")
    func requestsSayWhatLanded() {
        let failed = FinishedNotifier.request(for: .failed(id: "E", title: "Weekly sync")).content
        #expect(failed.title == "Couldn't transcribe “Weekly sync”")
        #expect(failed.body == "The audio is saved.")
        #expect(failed.sound != nil)
        #expect(failed.categoryIdentifier == FinishedNotifier.failedCategoryID)
        #expect(FinishedNotifier.entryBody(seconds: 2_280, speakers: 3) == "\(LibraryRowFormat.duration(2_280) ?? "") · 3 speakers")
        #expect(FinishedNotifier.entryBody(seconds: 2_280, speakers: 1) == LibraryRowFormat.duration(2_280))
        #expect(FinishedNotifier.entryBody(seconds: 0, speakers: 0) == "Transcription finished.")
    }
}
