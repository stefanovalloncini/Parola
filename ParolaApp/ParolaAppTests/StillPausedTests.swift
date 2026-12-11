import Foundation
import Testing
import UserNotifications
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Still paused")
struct StillPausedTests {
    private struct Rig {
        let model: AppModel
        let clock: TestClock
    }

    private func pausedTake(_ label: String) async throws -> Rig {
        let clock = TestClock()
        let model = makeRecordingModel("still-paused-\(label)", clock: clock)
        model.settings.recordingStopAction = .saveAudioOnly
        try await startMeteredTake(model)
        let sleepers = clock.sleeperCount
        #expect(model.pauseTake())
        let waiting = await waitUntil { clock.sleeperCount > sleepers }
        #expect(waiting)
        return Rig(model: model, clock: clock)
    }

    @Test("one notice at five minutes paused, with Resume and Finish, and no other however long it stays")
    func firesOnceAtFiveMinutes() async throws {
        let rig = try await pausedTake("once")
        let take = try #require(rig.model.recording)
        #expect(AppModel.stillPausedAfter == .seconds(300))

        rig.clock.advance(by: .seconds(299))
        await settle()
        #expect(rig.model.stillPausedTake == nil)

        rig.clock.advance(by: .seconds(1))
        let raised = await waitUntil { rig.model.stillPausedTake != nil }
        #expect(raised)
        let notice = try #require(rig.model.exportNotice)
        #expect(notice.message == "Recording paused for 5 minutes")
        #expect(notice.actions.map(\.title) == ["Resume", "Finish"])
        #expect(notice.actions.map(\.handler) == [.resumeTake(take.takeID), .finishTake(take.takeID)])
        let paused = try #require(rig.model.recording)
        #expect(TakeRemote.warning(for: paused, in: rig.model)?.message == "Recording paused for 5 minutes")
        #expect(TakeRemote.warning(for: paused, in: rig.model)?.symbol == "pause.circle")

        rig.clock.advance(by: .seconds(3600))
        await settle()
        #expect(rig.model.exportNotice?.id == notice.id, "it does not repeat")
        await rig.model.discardTake()
    }

    @Test("resuming clears it, and the next pause waits its own five minutes")
    func resumeClearsIt() async throws {
        let rig = try await pausedTake("resume")
        rig.clock.advance(by: .seconds(300))
        await waitUntil { rig.model.stillPausedTake != nil }

        #expect(rig.model.resumeTake())
        #expect(rig.model.stillPausedTake == nil)
        #expect(rig.model.exportNotice == nil)
        let resumed = try #require(rig.model.recording)
        #expect(TakeRemote.warning(for: resumed, in: rig.model) == nil)

        let sleepers = rig.clock.sleeperCount
        #expect(rig.model.pauseTake())
        await waitUntil { rig.clock.sleeperCount > sleepers }
        rig.clock.advance(by: .seconds(120))
        await settle()
        #expect(rig.model.stillPausedTake == nil, "a resume before five minutes resets the wait")
        rig.clock.advance(by: .seconds(180))
        let again = await waitUntil { rig.model.stillPausedTake != nil }
        #expect(again)
        await rig.model.discardTake()
    }

    @Test("a resume before five minutes means no notice at all")
    func earlyResumeMeansNoNotice() async throws {
        let rig = try await pausedTake("early")
        rig.clock.advance(by: .seconds(240))
        await settle()
        #expect(rig.model.resumeTake())
        rig.clock.advance(by: .seconds(600))
        await settle()
        #expect(rig.model.stillPausedTake == nil)
        #expect(rig.model.exportNotice == nil)
        await rig.model.discardTake()
    }

    @Test("the notice's Resume picks the take up, and its Finish stops it")
    func noticeButtonsAct() async throws {
        let resuming = try await pausedTake("button-resume")
        resuming.clock.advance(by: .seconds(300))
        await waitUntil { resuming.model.exportNotice != nil }
        let resume = try #require(resuming.model.exportNotice?.actions.first)
        resuming.model.performNoticeAction(resume)
        #expect(resuming.model.recording?.state == .recording)
        await resuming.model.discardTake()

        let finishing = try await pausedTake("button-finish")
        finishing.clock.advance(by: .seconds(300))
        await waitUntil { finishing.model.exportNotice != nil }
        let finish = try #require(finishing.model.exportNotice?.actions.last)
        finishing.model.performNoticeAction(finish)
        #expect(finishing.model.recording?.isCapturing == false)
        #expect(finishing.model.stillPausedTake == nil)
        await waitUntil { !finishing.model.recordingActive }
    }

    @Test("a pause the Mac's sleep made waits for no reminder: its own notice says so")
    func sleepPauseHasNoReminder() async throws {
        let clock = TestClock()
        let model = makeRecordingModel("still-paused-sleep", clock: clock)
        try await startMeteredTake(model)
        model.systemWillSleep()
        #expect(model.recording?.isPaused == true)
        clock.advance(by: .seconds(600))
        await settle()
        #expect(model.stillPausedTake == nil)
        await model.discardTake()
    }

    @Test("its notification has Resume and Finish, plays no sound, and answers for its own take only")
    func notificationReadsAndAnswers() async throws {
        let request = MeetingNotifier.pausedRequest(for: StillPausedTake(takeID: 7, takeTitle: "Standup"))
        #expect(request.content.title == "Recording paused for 5 minutes")
        #expect(request.content.body == "Standup")
        #expect(request.content.sound == nil)
        #expect(request.content.categoryIdentifier == MeetingNotifier.pausedCategoryID)
        let category = MeetingNotifier.pausedCategory()
        #expect(category.actions.map(\.title) == ["Resume", "Finish"])
        #expect(category.actions.allSatisfy { !$0.options.contains(.foreground) })
        let italian = try #require(Bundle.main.path(forResource: "it", ofType: "lproj").flatMap(Bundle.init(path:)))
        #expect(AppModel.stillPausedMessage(bundle: italian) == "Registrazione in pausa da 5 minuti")
        #expect(MeetingNotifier.pausedCategory(bundle: italian).actions.map(\.title) == ["Riprendi", "Termina"])

        let rig = try await pausedTake("notification")
        let notifier = MeetingNotifier(center: SilentNotificationCenter(), promptInView: { false })
        notifier.bind(rig.model)
        rig.clock.advance(by: .seconds(300))
        await waitUntil { rig.model.stillPausedTake != nil }
        let take = try #require(rig.model.recording?.takeID)

        notifier.respond(to: MeetingNotifier.resumeActionID, take: take + 1)
        #expect(rig.model.recording?.isPaused == true, "a notification for another take does nothing")
        notifier.respond(to: MeetingNotifier.resumeActionID, take: take)
        #expect(rig.model.recording?.state == .recording)
        await rig.model.discardTake()
    }
}

/// Takes what is posted and says nothing back.
@MainActor
private final class SilentNotificationCenter: NotificationCenterGateway {
    func register(_ categories: [UNNotificationCategory], delegate: any UNUserNotificationCenterDelegate) {}
    func authorizationStatus() async -> UNAuthorizationStatus { .authorized }
    func requestAuthorization() async -> Bool { true }
    func post(_ request: UNNotificationRequest) {}
    func withdraw(_ identifier: String) {}
}
