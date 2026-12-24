import AppKit
import UserNotifications

/// The meeting prompt as a notification, for when Parola's window can't show it; its buttons answer as the prompt's do. It also tells about a take a call started without asking.
@MainActor
final class MeetingNotifier: NSObject {
    nonisolated static let categoryID = "app.parola.meeting"
    nonisolated static let requestID = "app.parola.meeting.prompt"
    nonisolated static let recordActionID = "app.parola.meeting.record"
    nonisolated static let notNowActionID = "app.parola.meeting.notNow"
    nonisolated static let appKey = "meetingApp"
    nonisolated static let meetingKey = "calendarMeeting"

    nonisolated static let startedCategoryID = "app.parola.meeting.started"
    nonisolated static let startedRequestID = "app.parola.meeting.started.notice"
    nonisolated static let failedRequestID = "app.parola.meeting.started.failed"
    nonisolated static let stopActionID = "app.parola.meeting.stop"
    nonisolated static let takeKey = "meetingTake"

    nonisolated static let endedCategoryID = "app.parola.meeting.ended"
    nonisolated static let endedRequestID = "app.parola.meeting.ended.prompt"
    nonisolated static let finishActionID = "app.parola.meeting.finish"
    nonisolated static let keepActionID = "app.parola.meeting.keep"

    nonisolated static let pausedCategoryID = "app.parola.take.paused"
    nonisolated static let pausedRequestID = "app.parola.take.paused.notice"
    nonisolated static let resumeActionID = "app.parola.take.resume"
    nonisolated static let finishPausedActionID = "app.parola.take.finishPaused"

    nonisolated static let quietCategoryID = "app.parola.take.quiet"
    nonisolated static let quietRequestID = "app.parola.take.quiet.notice"

    private weak var model: AppModel?
    private let center: any NotificationCenterGateway
    private let promptInView: @MainActor () -> Bool
    private let stageInView: @MainActor () -> Bool
    private let bringForward: @MainActor (AppModel) -> Void
    private var askedForPermission = false
    private var posting: Task<Void, Never>?
    private var postingStarting: Task<Void, Never>?
    private var postingStarted: Task<Void, Never>?
    private var postingEnded: Task<Void, Never>?
    private var postingPaused: Task<Void, Never>?
    private var postingQuiet: Task<Void, Never>?
    private var quietReminder = QuietTakeReminder()
    /// The app whose notification is out.
    private(set) var postedApp: String?
    /// The calendar meeting whose notification is out, under the same identifier as a call's: only one of them is ever up.
    private(set) var postedMeeting: String?
    /// The take whose "recording started" notification is out.
    private(set) var postedStartedTake: Int?
    /// The take whose "call ended" question is out.
    private(set) var postedEndedTake: Int?
    /// The take whose "still paused" reminder is out.
    private(set) var postedPausedTake: Int?
    /// The take whose "still recording" reminder is out.
    private(set) var postedQuietTake: Int?

    init(
        center: any NotificationCenterGateway,
        promptInView: @escaping @MainActor () -> Bool,
        stageInView: @escaping @MainActor () -> Bool = { false },
        bringForward: @escaping @MainActor (AppModel) -> Void = { $0.bringMainWindowForward() }
    ) {
        self.center = center
        self.promptInView = promptInView
        self.stageInView = stageInView
        self.bringForward = bringForward
    }

    /// Follows the model's prompt from now on; a notification an earlier launch left behind goes.
    func bind(_ model: AppModel) {
        self.model = model
        model.meetingNotifier = self
        center.register(Self.categories(), delegate: self)
        withdraw()
        windowLostSight()
    }

    /// Catches a prompt the window never showed: called once at bind, and again whenever the window resigns active.
    func windowLostSight() {
        if !promptInView(), let app = model?.meetingDetectedApp, postedApp == nil, posting == nil {
            posting = Task { [weak self] in await self?.post(app) }
        }
        if let starting = model?.calendarMeetings.starting, postedMeeting == nil, postingStarting == nil {
            meetingStartingRaised(starting.meeting)
        }
        if !stageInView(), let prompt = model?.callEndPrompt, postedEndedTake == nil, postingEnded == nil {
            callEndRaised(prompt)
        }
        if let paused = model?.stillPausedTake, postedPausedTake == nil, postingPaused == nil {
            stillPausedRaised(paused)
        }
    }

    /// Takes every notification out of Notification Center, as a quit must: no prompt is left for its buttons to answer.
    func withdraw() {
        posting?.cancel()
        posting = nil
        postedApp = nil
        postingStarting?.cancel()
        postingStarting = nil
        postedMeeting = nil
        postingStarted?.cancel()
        postingStarted = nil
        postedStartedTake = nil
        postingEnded?.cancel()
        postingEnded = nil
        postedEndedTake = nil
        postingPaused?.cancel()
        postingPaused = nil
        postedPausedTake = nil
        postingQuiet?.cancel()
        postingQuiet = nil
        postedQuietTake = nil
        center.withdraw(Self.requestID)
        center.withdraw(Self.startedRequestID)
        center.withdraw(Self.endedRequestID)
        center.withdraw(Self.pausedRequestID)
        center.withdraw(Self.quietRequestID)
    }

    func promptRaised(_ app: String) {
        guard !promptInView() else { return }
        posting?.cancel()
        posting = Task { [weak self] in await self?.post(app) }
    }

    func promptLowered() {
        if postedApp != nil {
            posting?.cancel()
            posting = nil
            postedApp = nil
            center.withdraw(Self.requestID)
        } else {
            posting?.cancel()
            posting = nil
        }
    }

    /// The prompt may have been answered while the permission question was up, so it is read again before posting.
    private func post(_ app: String) async {
        guard await mayPost(), !Task.isCancelled, model?.meetingDetectedApp == app else { return }
        center.post(Self.request(for: app))
        postedApp = app
    }

    /// A calendar meeting began; unless the window shows its prompt, a notification asks, with Record and Not Now as a call's does.
    func meetingStartingRaised(_ meeting: UpcomingMeeting) {
        guard !promptInView() else { return }
        postingStarting?.cancel()
        postingStarting = Task { [weak self] in
            guard let self, await self.mayPost(), !Task.isCancelled, self.model?.calendarMeetings.starting?.meeting.id == meeting.id else { return }
            self.center.post(Self.request(for: meeting))
            self.postedMeeting = meeting.id
        }
    }

    func meetingStartingLowered() {
        postingStarting?.cancel()
        postingStarting = nil
        guard postedMeeting != nil else { return }
        postedMeeting = nil
        center.withdraw(Self.requestID)
    }

    /// A call started a take without asking; unless the window is showing it, a notification says so, with a way to stop it.
    func callRecordingStarted(takeID: Int, callName: String) {
        guard !promptInView() else { return }
        postingStarted?.cancel()
        postingStarted = Task { [weak self] in
            guard let self, await self.mayPost(), !Task.isCancelled, self.model?.activeTake?.id == takeID else { return }
            self.center.post(Self.startedRequest(callName: callName, takeID: takeID))
            self.postedStartedTake = takeID
        }
    }

    /// The take a call started could not begin; the reason is the take's own.
    func callRecordingFailed(_ message: String) {
        Task { [weak self] in
            guard let self, await self.mayPost() else { return }
            self.center.post(Self.failedRequest(message: message))
        }
    }

    /// The call the take records ended; unless the Stage is showing the question, a notification asks it, with Finish and Keep Recording.
    func callEndRaised(_ prompt: CallEndPrompt) {
        guard !stageInView() else { return }
        postingEnded?.cancel()
        postingEnded = Task { [weak self] in
            guard let self, await self.mayPost(), !Task.isCancelled, self.model?.callEndPrompt == prompt else { return }
            self.center.post(Self.endedRequest(for: prompt))
            self.postedEndedTake = prompt.takeID
        }
    }

    func callEndLowered() {
        postingEnded?.cancel()
        postingEnded = nil
        guard postedEndedTake != nil else { return }
        postedEndedTake = nil
        center.withdraw(Self.endedRequestID)
    }

    /// A take left paused; unless Parola's window is in front, where its notice shows, a notification says so, with Resume and Finish, and no sound.
    func stillPausedRaised(_ paused: StillPausedTake) {
        guard !promptInView() else { return }
        postingPaused?.cancel()
        postingPaused = Task { [weak self] in
            guard let self, await self.mayPost(), !Task.isCancelled, self.model?.stillPausedTake == paused else { return }
            self.center.post(Self.pausedRequest(for: paused))
            self.postedPausedTake = paused.takeID
        }
    }

    func stillPausedLowered() {
        postingPaused?.cancel()
        postingPaused = nil
        guard postedPausedTake != nil else { return }
        postedPausedTake = nil
        center.withdraw(Self.pausedRequestID)
    }

    /// The running take's level was read. Sound that comes back leaves the reminder out: whoever made it may be on the way to answer it.
    func takeHeard(_ take: Int, lastSound: ContinuousClock.Instant?, since start: ContinuousClock.Instant) {
        guard quietReminder.isDue(take: take, lastSound: lastSound, since: start) else { return }
        postingQuiet?.cancel()
        postingQuiet = Task { [weak self] in
            guard let self, await self.mayPost(), !Task.isCancelled, let model = self.model, model.activeTake?.id == take,
                  model.recording?.state == .recording else { return }
            self.center.post(Self.quietRequest(takeID: take))
            self.postedQuietTake = take
        }
    }

    /// The take paused or ended, and with it the stretch the reminder was about.
    func quietTakeOver() {
        quietReminder = QuietTakeReminder()
        postingQuiet?.cancel()
        postingQuiet = nil
        guard postedQuietTake != nil else { return }
        postedQuietTake = nil
        center.withdraw(Self.quietRequestID)
    }

    func callRecordingEnded() {
        postingStarted?.cancel()
        postingStarted = nil
        withdrawStarted()
    }

    private func withdrawStarted() {
        guard postedStartedTake != nil else { return }
        postedStartedTake = nil
        center.withdraw(Self.startedRequestID)
    }

    /// Asked once, the first time there is something to post; an answer still pending posts nothing.
    private func mayPost() async -> Bool {
        switch await center.authorizationStatus() {
        case .authorized, .provisional:
            return true
        case .notDetermined:
            guard !askedForPermission else { return false }
            askedForPermission = true
            return await center.requestAuthorization()
        default:
            return false
        }
    }

    /// The notification's buttons act only on the prompt they were posted for; its body brings Parola forward with the prompt up.
    func respond(to action: String, app: String) {
        guard let model else { return }
        switch action {
        case Self.recordActionID:
            guard model.meetingDetectedApp == app else { return }
            model.startMeetingRecording()
        case Self.notNowActionID:
            guard model.meetingDetectedApp == app else { return }
            model.dismissMeetingPrompt()
        case UNNotificationDefaultActionIdentifier:
            bringForward(model)
        default:
            break
        }
    }

    /// Record and Not Now act only on the meeting the notification was posted for.
    func respond(to action: String, meeting: String) {
        guard let model else { return }
        switch action {
        case Self.recordActionID:
            guard model.calendarMeetings.starting?.meeting.id == meeting else { return }
            model.calendarMeetings.recordStarting()
        case Self.notNowActionID:
            guard model.calendarMeetings.starting?.meeting.id == meeting else { return }
            model.calendarMeetings.dismissStarting()
        case UNNotificationDefaultActionIdentifier:
            bringForward(model)
        default:
            break
        }
    }

    /// Stop acts on the take the notification was posted for and on no later one.
    func respond(to action: String, take: Int) {
        guard let model else { return }
        switch action {
        case Self.stopActionID:
            guard model.activeTake?.id == take, model.takeIsRunning else { return }
            TakeRemote.stop(model)
        case Self.finishActionID:
            guard model.callEndPrompt?.takeID == take else { return }
            TakeRemote.finish(model)
        case Self.keepActionID:
            guard model.callEndPrompt?.takeID == take else { return }
            TakeRemote.keepRecording(model)
        case Self.resumeActionID:
            guard model.stillPausedTake?.takeID == take else { return }
            model.resumeTake()
        case Self.finishPausedActionID:
            guard model.stillPausedTake?.takeID == take else { return }
            TakeRemote.stop(model)
        case UNNotificationDefaultActionIdentifier:
            bringForward(model)
        default:
            break
        }
    }

    nonisolated static func request(for app: String, bundle: Bundle = .main) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = AppModel.callStartedTitle(for: app, bundle: bundle)
        content.body = AppModel.callStartedQuestion(bundle: bundle)
        content.categoryIdentifier = categoryID
        content.userInfo = [appKey: app]
        content.sound = .default
        return UNNotificationRequest(identifier: requestID, content: content, trigger: nil)
    }

    nonisolated static func request(for meeting: UpcomingMeeting, bundle: Bundle = .main) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = CalendarMeetings.startingTitle(meeting.title, bundle: bundle)
        content.body = AppModel.callStartedQuestion(bundle: bundle)
        content.categoryIdentifier = categoryID
        content.userInfo = [meetingKey: meeting.id]
        content.sound = .default
        return UNNotificationRequest(identifier: requestID, content: content, trigger: nil)
    }

    nonisolated static func startedRequest(callName: String, takeID: Int, bundle: Bundle = .main) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Recording started", bundle: bundle)
        content.body = MeetingDetector.isBrowserName(callName)
            ? String(localized: "Parola is recording the call in \(callName).", bundle: bundle)
            : String(localized: "Parola is recording the \(callName) call.", bundle: bundle)
        content.categoryIdentifier = startedCategoryID
        content.userInfo = [takeKey: takeID]
        return UNNotificationRequest(identifier: startedRequestID, content: content, trigger: nil)
    }

    nonisolated static func endedRequest(for prompt: CallEndPrompt, bundle: Bundle = .main) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Call ended", bundle: bundle)
        content.body = prompt.finishes == nil
            ? String(localized: "Finish recording “\(prompt.takeTitle)”?", bundle: bundle)
            : String(localized: "Parola finishes recording “\(prompt.takeTitle)” in 10 seconds.", bundle: bundle)
        content.categoryIdentifier = endedCategoryID
        content.userInfo = [takeKey: prompt.takeID]
        content.sound = .default
        return UNNotificationRequest(identifier: endedRequestID, content: content, trigger: nil)
    }

    nonisolated static func pausedRequest(for paused: StillPausedTake, bundle: Bundle = .main) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = AppModel.stillPausedMessage(bundle: bundle)
        content.body = paused.takeTitle
        content.categoryIdentifier = pausedCategoryID
        content.userInfo = [takeKey: paused.takeID]
        return UNNotificationRequest(identifier: pausedRequestID, content: content, trigger: nil)
    }

    nonisolated static func quietRequest(takeID: Int, bundle: Bundle = .main) -> UNNotificationRequest {
        let minutes = Int(QuietTakeReminder.after.components.seconds / 60)
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Still recording", bundle: bundle)
        content.body = String(localized: "Nothing heard for \(minutes) minutes.", bundle: bundle)
        content.categoryIdentifier = quietCategoryID
        content.userInfo = [takeKey: takeID]
        return UNNotificationRequest(identifier: quietRequestID, content: content, trigger: nil)
    }

    nonisolated static func failedRequest(message: String, bundle: Bundle = .main) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Couldn't record the call", bundle: bundle)
        content.body = message
        content.sound = .default
        return UNNotificationRequest(identifier: failedRequestID, content: content, trigger: nil)
    }

    /// No `.foreground`: Record starts the take in place, as the menu bar's Record does, instead of activating Parola.
    nonisolated static func category(bundle: Bundle = .main) -> UNNotificationCategory {
        let record = UNNotificationAction(
            identifier: recordActionID, title: String(localized: "Record Meeting", bundle: bundle), options: []
        )
        let notNow = UNNotificationAction(identifier: notNowActionID, title: String(localized: "Not Now", bundle: bundle), options: [])
        return UNNotificationCategory(identifier: categoryID, actions: [record, notNow], intentIdentifiers: [], options: [])
    }

    nonisolated static func startedCategory(bundle: Bundle = .main) -> UNNotificationCategory {
        let stop = UNNotificationAction(identifier: stopActionID, title: String(localized: "Stop Recording", bundle: bundle), options: [])
        return UNNotificationCategory(identifier: startedCategoryID, actions: [stop], intentIdentifiers: [], options: [])
    }

    /// No `.foreground`: the answer is given in place, and Parola stays where it is.
    nonisolated static func endedCategory(bundle: Bundle = .main) -> UNNotificationCategory {
        let finish = UNNotificationAction(identifier: finishActionID, title: String(localized: "Finish", bundle: bundle), options: [])
        let keep = UNNotificationAction(identifier: keepActionID, title: String(localized: "Keep Recording", bundle: bundle), options: [])
        return UNNotificationCategory(identifier: endedCategoryID, actions: [finish, keep], intentIdentifiers: [], options: [])
    }

    /// No `.foreground`: Resume and Finish act in place, as the pill's buttons do.
    nonisolated static func pausedCategory(bundle: Bundle = .main) -> UNNotificationCategory {
        let resume = UNNotificationAction(identifier: resumeActionID, title: String(localized: "Resume", bundle: bundle), options: [])
        let finish = UNNotificationAction(identifier: finishPausedActionID, title: String(localized: "Finish", bundle: bundle), options: [])
        return UNNotificationCategory(identifier: pausedCategoryID, actions: [resume, finish], intentIdentifiers: [], options: [])
    }

    nonisolated static func quietCategory(bundle: Bundle = .main) -> UNNotificationCategory {
        let finish = UNNotificationAction(identifier: stopActionID, title: String(localized: "Finish", bundle: bundle), options: [])
        return UNNotificationCategory(identifier: quietCategoryID, actions: [finish], intentIdentifiers: [], options: [])
    }

    /// Every category in one list: the center replaces what it had with whatever it is given last.
    nonisolated static func categories(bundle: Bundle = .main) -> [UNNotificationCategory] {
        [
            category(bundle: bundle), startedCategory(bundle: bundle), endedCategory(bundle: bundle), pausedCategory(bundle: bundle),
            quietCategory(bundle: bundle),
        ]
    }
}

extension MeetingNotifier: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        let info = request.content.userInfo
        switch request.content.categoryIdentifier {
        case Self.categoryID:
            guard request.identifier == Self.requestID else { return }
            if let app = info[Self.appKey] as? String {
                await respond(to: response.actionIdentifier, app: app)
            } else if let meeting = info[Self.meetingKey] as? String {
                await respond(to: response.actionIdentifier, meeting: meeting)
            }
        case Self.startedCategoryID, Self.endedCategoryID, Self.pausedCategoryID, Self.quietCategoryID:
            guard let take = info[Self.takeKey] as? Int else { return }
            await respond(to: response.actionIdentifier, take: take)
        default:
            return
        }
    }

    /// Posted only when the window can't show it, so it shows even while Parola is the app in front.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
