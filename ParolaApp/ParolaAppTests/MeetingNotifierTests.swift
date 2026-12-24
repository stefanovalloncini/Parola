import Foundation
import Testing
import UserNotifications
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// Stands in for the notification center: it records what Parola posts and withdraws, and answers the permission question as the test says.
@MainActor
private final class FakeNotificationCenter: NotificationCenterGateway {
    var status: UNAuthorizationStatus
    var grants: Bool
    var statusReads = 0
    var asks = 0
    var registered: [UNNotificationCategory] = []
    var registerCalls = 0
    var posted: [UNNotificationRequest] = []
    var withdrawn: [String] = []
    private var heldAnswer: CheckedContinuation<Void, Never>?
    var holdsAnswer = false

    init(status: UNAuthorizationStatus = .authorized, grants: Bool = true) {
        self.status = status
        self.grants = grants
    }

    func register(_ categories: [UNNotificationCategory], delegate: any UNUserNotificationCenterDelegate) {
        registerCalls += 1
        registered.append(contentsOf: categories)
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        statusReads += 1
        return status
    }

    func requestAuthorization() async -> Bool {
        asks += 1
        if holdsAnswer { await withCheckedContinuation { heldAnswer = $0 } }
        if grants { status = .authorized }
        return grants
    }

    func answer() {
        heldAnswer?.resume()
        heldAnswer = nil
    }

    func post(_ request: UNNotificationRequest) {
        posted.append(request)
    }

    func withdraw(_ identifier: String) {
        withdrawn.append(identifier)
    }
}

@MainActor
private final class Flag {
    var value: Bool
    init(_ value: Bool) { self.value = value }
}

@MainActor
@Suite("Meeting notification")
struct MeetingNotifierTests {
    enum Exit: String, CaseIterable, CustomTestStringConvertible {
        case appQuits, takeStarts, recordInWindow, notNowInWindow, detectionOff
        var testDescription: String { rawValue }
    }

    private struct Rig {
        let model: AppModel
        let center: FakeNotificationCenter
        let notifier: MeetingNotifier
        let inView: Flag
        let stageInView: Flag
        let broughtForward: Calls
    }

    private func rig(
        _ label: String, center: FakeNotificationCenter = FakeNotificationCenter(), inView: Bool = false, stageInView: Bool = false
    ) -> Rig {
        let model = makeRecordingModel("meeting-notifier-\(label)")
        model.settings.useStreaming = false
        model.settings.meetingRecordsMicrophone = false
        model.takeCaptureOverride = { _ in StubSource(url: URL(fileURLWithPath: "/dev/null")) }
        model.meetingDetector.isEnabled = true
        let flag = Flag(inView)
        let stageFlag = Flag(stageInView)
        let calls = Calls()
        let notifier = MeetingNotifier(
            center: center,
            promptInView: { flag.value },
            stageInView: { stageFlag.value },
            bringForward: { _ in calls.count += 1 }
        )
        notifier.bind(model)
        center.withdrawn.removeAll()
        return Rig(model: model, center: center, notifier: notifier, inView: flag, stageInView: stageFlag, broughtForward: calls)
    }

    private func italianBundle() throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    @Test("binding registers every category in one call, and clears a notification an earlier launch left")
    func bindRegistersTheCategories() {
        let center = FakeNotificationCenter()
        let model = makeRecordingModel("meeting-notifier-bind")
        let notifier = MeetingNotifier(center: center, promptInView: { false })

        notifier.bind(model)

        #expect(model.meetingNotifier === notifier)
        #expect(center.registerCalls == 1)
        #expect(center.registered.map(\.identifier) == [
            MeetingNotifier.categoryID, MeetingNotifier.startedCategoryID, MeetingNotifier.endedCategoryID, MeetingNotifier.pausedCategoryID,
            MeetingNotifier.quietCategoryID,
        ])
        #expect(center.registered.first?.actions.map(\.title) == ["Record Meeting", "Not Now"])
        #expect(center.registered.first?.actions.first?.options.contains(.foreground) == false)
        #expect(center.registered.first?.actions.last?.options.contains(.foreground) == false)
        #expect(center.registered[1].actions.map(\.title) == ["Stop Recording"])
        #expect(center.registered[2].actions.map(\.title) == ["Finish", "Keep Recording"])
        #expect(center.registered[3].actions.map(\.title) == ["Resume", "Finish"])
        #expect(center.registered[4].actions.map(\.title) == ["Finish"])
        #expect(center.registered.dropFirst().flatMap(\.actions).allSatisfy { !$0.options.contains(.foreground) })
        #expect(center.withdrawn == [
            MeetingNotifier.requestID, MeetingNotifier.startedRequestID, MeetingNotifier.endedRequestID, MeetingNotifier.pausedRequestID,
            MeetingNotifier.quietRequestID,
        ])
    }

    @Test("the reminder is due once after half an hour with no sound, and a sound or another take starts the count anew")
    func quietReminderIsDueOncePerStretch() {
        var reminder = QuietTakeReminder()
        let start = ContinuousClock.now
        func due(_ minute: Int, take: Int = 1, sound: Int? = nil, since: Int = 0) -> Bool {
            reminder.isDue(
                take: take, lastSound: sound.map { start + .seconds($0 * 60) }, since: start + .seconds(since * 60), now: start + .seconds(minute * 60)
            )
        }
        #expect(!due(29))
        #expect(due(30))
        #expect(!due(31) && !due(300))
        #expect(!due(310, sound: 305), "somebody spoke")
        #expect(!due(334, sound: 305))
        #expect(due(335, sound: 305))
        #expect(!due(336, take: 2, since: 335))
        #expect(due(365, take: 2, since: 335))
    }

    @Test("a recording that hears nothing is reminded of silently, with Finish; a pause takes the reminder back, and Finish stops only its own take")
    func quietTakeIsRemindedOf() async throws {
        let rig = rig("quiet")
        rig.model.settings.recordingStopAction = .saveAudioOnly
        rig.model.takeCaptureOverride = nil
        try await startMeteredTake(rig.model)
        let take = try #require(rig.model.activeTake?.id)
        let longAgo = ContinuousClock.now - QuietTakeReminder.after

        rig.notifier.takeHeard(take, lastSound: nil, since: longAgo)
        rig.notifier.takeHeard(take, lastSound: nil, since: longAgo)
        #expect(await waitUntil { rig.center.posted.count == 1 })
        await settle()
        let request = try #require(rig.center.posted.first)
        #expect(rig.center.posted.count == 1)
        #expect(request.content.title == "Still recording")
        #expect(request.content.body == "Nothing heard for 30 minutes.")
        #expect(request.content.sound == nil)
        #expect(rig.model.recording?.state == .recording)
        #expect(MeetingNotifier.quietRequest(takeID: take, bundle: try italianBundle()).content.body == "Nessun suono da 30 minuti.")

        #expect(rig.model.pauseTake())
        #expect(rig.center.withdrawn.contains(MeetingNotifier.quietRequestID))
        #expect(rig.model.resumeTake())

        rig.notifier.respond(to: MeetingNotifier.stopActionID, take: take + 1)
        #expect(rig.model.recording?.isCapturing == true)
        rig.notifier.respond(to: MeetingNotifier.stopActionID, take: take)
        #expect(rig.model.recording?.isCapturing == false)
        await waitUntil { !rig.model.recordingActive }
    }

    @Test("a prompt raised while the main window is key posts nothing and asks nothing")
    func keyWindowPostsNothing() async {
        let rig = rig("key", inView: true)

        rig.model.meetingDetector.fire(appName: "Acme Conference")
        await settle()

        #expect(rig.model.meetingDetectedApp == "Acme Conference")
        #expect(rig.center.posted.isEmpty)
        #expect(rig.center.statusReads == 0)
        #expect(rig.center.asks == 0)
    }

    @Test("a prompt the launch scan raised before this notifier existed posts once bind catches up")
    func launchScanPostsAtBind() async {
        let center = FakeNotificationCenter()
        let model = makeRecordingModel("meeting-notifier-launch-scan")
        model.meetingDetectedApp = "Acme Conference"
        let notifier = MeetingNotifier(center: center, promptInView: { false })

        notifier.bind(model)
        let posted = await waitUntil { center.posted.count == 1 }

        #expect(posted)
        #expect(notifier.postedApp == "Acme Conference")
    }

    @Test("bind checks nothing when the window can already show the waiting prompt")
    func bindPostsNothingWithTheWindowKey() async {
        let center = FakeNotificationCenter()
        let model = makeRecordingModel("meeting-notifier-launch-scan-key")
        model.meetingDetectedApp = "Acme Conference"
        let notifier = MeetingNotifier(center: center, promptInView: { true })

        notifier.bind(model)
        await settle()

        #expect(center.posted.isEmpty)
        #expect(notifier.postedApp == nil)
    }

    @Test("a prompt raised while the window was key posts once the window stops showing it")
    func windowLostSightPostsALatePrompt() async {
        let rig = rig("lost-sight", inView: true)
        rig.model.meetingDetector.fire(appName: "Acme Conference")
        await settle()
        #expect(rig.center.posted.isEmpty, "the window could show it, so nothing posted yet")

        rig.inView.value = false
        rig.notifier.windowLostSight()
        let posted = await waitUntil { rig.center.posted.count == 1 }

        #expect(posted)
        #expect(rig.notifier.postedApp == "Acme Conference")
    }

    @Test("leaving the front twice posts only once for the same detection")
    func windowLostSightPostsOnlyOnce() async {
        let rig = rig("lost-sight-twice", inView: true)
        rig.model.meetingDetector.fire(appName: "Acme Conference")
        await settle()

        rig.inView.value = false
        rig.notifier.windowLostSight()
        let posted = await waitUntil { rig.center.posted.count == 1 }
        rig.notifier.windowLostSight()
        await settle()

        #expect(posted)
        #expect(rig.center.posted.count == 1)
    }

    @Test("a prompt raised behind Parola's back posts one notification for it, and a second detection posts no other")
    func backgroundedPostsOnce() async {
        let rig = rig("backgrounded")

        rig.model.meetingDetector.fire(appName: "Acme Conference")
        let posted = await waitUntil { rig.center.posted.count == 1 }
        rig.model.meetingDetector.fire(appName: "Other Conference")
        await settle()

        #expect(posted)
        #expect(rig.center.posted.count == 1)
        let request = rig.center.posted.first
        #expect(request?.identifier == MeetingNotifier.requestID)
        #expect(request?.content.title == "Acme Conference call started")
        #expect(request?.content.body == "Record it with Parola?")
        #expect(request?.content.categoryIdentifier == MeetingNotifier.categoryID)
        #expect(request?.content.userInfo[MeetingNotifier.appKey] as? String == "Acme Conference")
        #expect(rig.notifier.postedApp == "Acme Conference")
    }

    @Test("the notification goes when the prompt does", arguments: Exit.allCases)
    func withdrawnOnEachExit(_ exit: Exit) async {
        let rig = rig("exit-\(exit.rawValue)")
        rig.model.meetingDetector.fire(appName: "Acme Conference")
        let posted = await waitUntil { rig.center.posted.count == 1 }
        #expect(posted)

        switch exit {
        case .appQuits: rig.model.meetingDetector.quit(appName: "Acme Conference")
        case .takeStarts: rig.model.startRecording(source: .microphone)
        case .recordInWindow: rig.model.startMeetingRecording()
        case .notNowInWindow: rig.model.dismissMeetingPrompt()
        case .detectionOff: rig.model.meetingDetector.isEnabled = false
        }

        #expect(rig.model.meetingDetectedApp == nil)
        #expect(rig.center.withdrawn == [MeetingNotifier.requestID])
        #expect(rig.notifier.postedApp == nil)
        if rig.model.recordingActive {
            await rig.model.discardTake()
            await waitUntil { !rig.model.recordingActive }
        }
        rig.model.meetingDetector.isEnabled = true
    }

    @Test("Record Meeting on the notification starts one meeting take, and pressing it again starts no other")
    func recordFromTheNotificationStartsOneTake() async {
        let rig = rig("record")
        rig.model.meetingDetector.fire(appName: "Acme Conference")
        let posted = await waitUntil { rig.center.posted.count == 1 }
        #expect(posted)

        rig.notifier.respond(to: MeetingNotifier.recordActionID, app: "Acme Conference")
        let take = rig.model.recording?.takeID
        rig.notifier.respond(to: MeetingNotifier.recordActionID, app: "Acme Conference")

        #expect(take != nil)
        #expect(rig.model.recording?.takeID == take)
        #expect(rig.model.activeTake?.category == .meeting)
        #expect(rig.model.recording?.source == .systemAudio)
        #expect(rig.model.meetingDetectedApp == nil)
        #expect(rig.center.withdrawn == [MeetingNotifier.requestID])
        #expect(rig.broughtForward.count == 0, "Record starts the take in place, as the menu bar's Record does")
        await rig.model.discardTake()
        await waitUntil { !rig.model.recordingActive }
    }

    @Test("Not Now on the notification answers the prompt as its own Not Now does, and starts nothing")
    func notNowFromTheNotification() async {
        let rig = rig("not-now")
        rig.model.meetingDetector.fire(appName: "Acme Conference")
        let posted = await waitUntil { rig.center.posted.count == 1 }
        #expect(posted)

        rig.notifier.respond(to: MeetingNotifier.notNowActionID, app: "Acme Conference")

        #expect(rig.model.meetingDetectedApp == nil)
        #expect(rig.model.recording == nil)
        #expect(rig.center.withdrawn == [MeetingNotifier.requestID])
        #expect(rig.broughtForward.count == 0)
    }

    @Test("a notification answered after its prompt went starts no take")
    func staleAnswerDoesNothing() async {
        let rig = rig("stale")
        rig.model.meetingDetector.fire(appName: "Acme Conference")
        let posted = await waitUntil { rig.center.posted.count == 1 }
        #expect(posted)
        rig.model.dismissMeetingPrompt()

        rig.notifier.respond(to: MeetingNotifier.recordActionID, app: "Acme Conference")
        rig.notifier.respond(to: MeetingNotifier.notNowActionID, app: "Acme Conference")

        #expect(rig.model.recording == nil)
    }

    @Test("clicking the notification brings Parola forward with the prompt still up")
    func clickBringsParolaForward() async {
        let rig = rig("click")
        rig.model.meetingDetector.fire(appName: "Acme Conference")
        let posted = await waitUntil { rig.center.posted.count == 1 }
        #expect(posted)

        rig.notifier.respond(to: UNNotificationDefaultActionIdentifier, app: "Acme Conference")

        #expect(rig.broughtForward.count == 1)
        #expect(rig.model.meetingDetectedApp == "Acme Conference")
        #expect(rig.model.recording == nil)
        #expect(rig.center.withdrawn.isEmpty)
    }

    @Test("permission is asked once, the first time there is something to post")
    func asksOnceThenPosts() async {
        let rig = rig("ask-once", center: FakeNotificationCenter(status: .notDetermined, grants: true))
        #expect(rig.center.asks == 0, "binding asks nothing")

        rig.model.meetingDetector.fire(appName: "Acme Conference")
        let first = await waitUntil { rig.center.posted.count == 1 }
        rig.model.dismissMeetingPrompt()
        rig.model.meetingDetector.fire(appName: "Other Conference")
        let second = await waitUntil { rig.center.posted.count == 2 }

        #expect(first)
        #expect(second)
        #expect(rig.center.asks == 1)
    }

    @Test("a refused or unanswered permission posts nothing, and Parola doesn't ask again", arguments: [
        UNAuthorizationStatus.denied, .notDetermined,
    ])
    func refusedPermissionPostsNothing(_ status: UNAuthorizationStatus) async {
        let rig = rig("refused-\(status.rawValue)", center: FakeNotificationCenter(status: status, grants: false))

        rig.model.meetingDetector.fire(appName: "Acme Conference")
        let read = await waitUntil { rig.center.statusReads == 1 }
        await settle()
        rig.model.dismissMeetingPrompt()
        rig.model.meetingDetector.fire(appName: "Other Conference")
        let readAgain = await waitUntil { rig.center.statusReads == 2 }
        await settle()

        #expect(read)
        #expect(readAgain)
        #expect(rig.center.posted.isEmpty)
        #expect(rig.center.asks == (status == .notDetermined ? 1 : 0))
    }

    @Test("a permission granted after the prompt was answered posts nothing")
    func lateGrantPostsNothing() async {
        let center = FakeNotificationCenter(status: .notDetermined, grants: true)
        center.holdsAnswer = true
        let rig = rig("late-grant", center: center)
        rig.model.meetingDetector.fire(appName: "Acme Conference")
        let asked = await waitUntil { center.asks == 1 }
        #expect(asked)

        rig.model.dismissMeetingPrompt()
        center.answer()
        await settle()

        #expect(center.posted.isEmpty)
        #expect(rig.notifier.postedApp == nil)
    }

    @Test("with meeting detection off, a meeting app posts nothing")
    func detectionOffPostsNothing() async {
        let rig = rig("detection-off")
        rig.model.meetingDetector.isEnabled = false

        rig.model.meetingDetector.fire(appName: "Acme Conference")
        await settle()

        #expect(rig.model.meetingDetectedApp == nil)
        #expect(rig.center.posted.isEmpty)
        #expect(rig.center.statusReads == 0)
        rig.model.meetingDetector.isEnabled = true
    }

    @Test("only a launch that watches for meetings for real reaches the notification center; no test host or sandbox does")
    func onlyARealLaunchNotifies() throws {
        let host = try #require(AppBootstrap.testHost(environment: ["XCTestConfigurationFilePath": ""]))
        let sandbox = try #require(AppBootstrap.test(from: ["Parola", "--test-mode"], environment: [:]))
        #expect(AppDelegate.postsMeetingNotifications(BootstrapSideEffect.all))
        #expect(!AppDelegate.postsMeetingNotifications(host.sideEffects))
        #expect(!AppDelegate.postsMeetingNotifications(sandbox.sideEffects))
        #expect(!AppDelegate.postsMeetingNotifications(BootstrapSideEffect.all.subtracting(
            FeatureSet(enabled: [.micRecording]).excludedSideEffects(mode: .normal)
        )), "a build without meetings has nothing to notify about")
        #expect(makeRecordingModel("meeting-notifier-none").meetingNotifier == nil)
    }

    /// A capture that meters as it starts, so a take on it records at once.
    private func meteredCapture(_ model: AppModel) throws {
        try FileManager.default.createDirectory(at: model.inflightRecordingsURL, withIntermediateDirectories: true)
        let file = try makeTakeWAV("notifier", seconds: 1, in: model.inflightRecordingsURL, prefix: "parola-system")
        model.takeCaptureOverride = { _ in DeletingCapture(file: file) }
    }

    @Test("a take a call started tells so once its capture is up, and its Stop never acts on another take")
    func autoStartedTakeIsAnnounced() async throws {
        let rig = rig("auto-start")
        try meteredCapture(rig.model)
        rig.model.settings.meetingAutoRecord = true

        rig.model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        let posted = await waitUntil { rig.center.posted.contains { $0.identifier == MeetingNotifier.startedRequestID } }

        #expect(posted)
        let request = try #require(rig.center.posted.first { $0.identifier == MeetingNotifier.startedRequestID })
        let take = try #require(rig.model.activeTake?.id)
        #expect(request.content.title == "Recording started")
        #expect(request.content.body == "Parola is recording the Zoom call.")
        #expect(request.content.categoryIdentifier == MeetingNotifier.startedCategoryID)
        #expect(request.content.userInfo[MeetingNotifier.takeKey] as? Int == take)
        #expect(rig.notifier.postedStartedTake == take)

        rig.notifier.respond(to: MeetingNotifier.stopActionID, take: take + 1)
        #expect(rig.model.takeIsRunning, "a Stop posted for another take leaves this one running")

        await rig.model.discardTake()
        await waitUntil { !rig.model.recordingActive }
        #expect(rig.center.withdrawn.contains(MeetingNotifier.startedRequestID), "the notice goes when its take does")
        #expect(rig.notifier.postedStartedTake == nil)
    }

    @Test("a browser call is named as the place in the started notice, and no notice comes while the window is key")
    func startedNoticeWordsAndWindow() async throws {
        let rig = rig("auto-start-browser")
        try meteredCapture(rig.model)
        rig.model.settings.meetingAutoRecord = true
        rig.model.meetingDetector.simulateStart(bundleID: "com.google.Chrome", host: nil)
        let posted = await waitUntil { rig.center.posted.contains { $0.identifier == MeetingNotifier.startedRequestID } }
        #expect(posted)
        #expect(rig.center.posted.last?.content.body == "Parola is recording the call in Chrome.")
        await rig.model.discardTake()
        await waitUntil { !rig.model.recordingActive }

        let seen = self.rig("auto-start-seen", inView: true)
        try meteredCapture(seen.model)
        seen.model.settings.meetingAutoRecord = true
        seen.model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        await waitUntil { seen.model.recording?.state == .recording }
        await settle()
        #expect(seen.center.posted.isEmpty)
        await seen.model.discardTake()
        await waitUntil { !seen.model.recordingActive }
    }

    @Test("a take a call could not start says why in a notification of its own")
    func failedStartIsAnnounced() async {
        let rig = rig("auto-start-failed")
        rig.model.takeCaptureOverride = { _ in FailingCapture() }
        rig.model.settings.meetingAutoRecord = true

        rig.model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        let posted = await waitUntil { rig.center.posted.contains { $0.identifier == MeetingNotifier.failedRequestID } }

        #expect(posted)
        let request = rig.center.posted.first { $0.identifier == MeetingNotifier.failedRequestID }
        #expect(request?.content.title == "Couldn't record the call")
        #expect(request?.content.body == rig.model.recording?.failureMessage)
        #expect(!rig.center.posted.contains { $0.identifier == MeetingNotifier.startedRequestID })
    }

    /// A Zoom call with a take recording it, on a notifier that has seen both.
    private func callTake(_ rig: Rig) async throws -> Int {
        try meteredCapture(rig.model)
        rig.model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        rig.model.startMeetingRecording()
        await waitUntil { rig.model.recording?.state == .recording }
        return try #require(rig.model.activeTake?.id)
    }

    @Test("a call that ended asks in a notification, which goes with the question and answers for its own take only")
    func callEndedQuestionIsAnswered() async throws {
        let rig = rig("call-ended")
        let take = try await callTake(rig)

        rig.model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: true)
        let posted = await waitUntil { rig.center.posted.contains { $0.identifier == MeetingNotifier.endedRequestID } }

        #expect(posted)
        let request = try #require(rig.center.posted.first { $0.identifier == MeetingNotifier.endedRequestID })
        #expect(request.content.title == "Call ended")
        #expect(request.content.body == "Finish recording “\(rig.model.recording?.title ?? "")”?")
        #expect(request.content.categoryIdentifier == MeetingNotifier.endedCategoryID)
        #expect(request.content.userInfo[MeetingNotifier.takeKey] as? Int == take)
        #expect(rig.notifier.postedEndedTake == take)

        rig.notifier.respond(to: MeetingNotifier.keepActionID, take: take)
        #expect(rig.model.callEndPrompt == nil)
        #expect(rig.model.takeIsRunning, "Keep Recording keeps it")
        #expect(rig.center.withdrawn.contains(MeetingNotifier.endedRequestID), "the notification goes with the question")
        #expect(rig.notifier.postedEndedTake == nil)
        await rig.model.discardTake()
        await waitUntil { !rig.model.recordingActive }
    }

    @Test("a Finish from a notification posted for an older take does nothing to the current one")
    func olderTakesFinishDoesNothing() async throws {
        let rig = rig("older-take")
        let older = try await callTake(rig)
        rig.model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: true)
        await waitUntil { rig.center.posted.contains { $0.identifier == MeetingNotifier.endedRequestID } }
        await rig.model.discardTake()
        await waitUntil { !rig.model.recordingActive }

        let current = try await callTake(rig)
        #expect(current != older)
        rig.model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: true)
        #expect(rig.model.callEndPrompt?.takeID == current)

        rig.notifier.respond(to: MeetingNotifier.finishActionID, take: older)
        rig.notifier.respond(to: MeetingNotifier.keepActionID, take: older)

        #expect(rig.model.takeIsRunning, "the older take's Finish never reached this one")
        #expect(rig.model.callEndPrompt?.takeID == current, "nor did its Keep Recording")
        await rig.model.discardTake()
        await waitUntil { !rig.model.recordingActive }
    }

    @Test("no notification asks while the Stage shows the question, and one does once the window stops showing it")
    func stageInViewAsksNothing() async throws {
        let rig = rig("stage-in-view", stageInView: true)
        _ = try await callTake(rig)

        rig.model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: true)
        await settle()
        #expect(rig.center.posted.isEmpty)

        rig.stageInView.value = false
        rig.notifier.windowLostSight()
        let posted = await waitUntil { rig.center.posted.contains { $0.identifier == MeetingNotifier.endedRequestID } }
        #expect(posted)
        await rig.model.discardTake()
        await waitUntil { !rig.model.recordingActive }
    }

    @Test("the notification and its buttons read in Italian")
    func italianCopy() throws {
        let bundle = try italianBundle()
        let request = MeetingNotifier.request(for: "Zoom", bundle: bundle)
        let category = MeetingNotifier.category(bundle: bundle)

        #expect(request.content.title == "È iniziata una chiamata su Zoom")
        #expect(request.content.body == "Registrarla con Parola?")
        #expect(category.actions.map(\.title) == ["Registra riunione", "Non ora"])
        #expect(MeetingNotifier.request(for: "Chrome", bundle: bundle).content.title == "È iniziata una chiamata in Chrome")

        let prompt = CallEndPrompt(takeID: 1, callName: "Zoom", takeTitle: "Riunione", finishes: nil)
        let ended = MeetingNotifier.endedRequest(for: prompt, bundle: bundle)
        #expect(ended.content.title == "Chiamata terminata")
        #expect(ended.content.body == "Terminare la registrazione “Riunione”?")
        #expect(MeetingNotifier.endedCategory(bundle: bundle).actions.map(\.title) == ["Termina", "Continua a registrare"])
        let counting = CallEndPrompt(takeID: 1, callName: "Zoom", takeTitle: "Riunione", finishes: Date())
        #expect(MeetingNotifier.endedRequest(for: counting, bundle: bundle).content.body == "Parola termina la registrazione “Riunione” tra 10 secondi.")
    }
}

private struct FailingCapture: LiveAudioSource {
    func start() async throws { throw SystemAudioDidNotStart() }
    func prepare() async throws -> URL { throw SystemAudioDidNotStart() }
    func cancel() async {}
}
