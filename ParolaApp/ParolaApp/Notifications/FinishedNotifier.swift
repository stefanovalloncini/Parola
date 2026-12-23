import AppKit
import ParolaCore
import UserNotifications

/// One run that has finished, and what its notification opens.
enum FinishedRun: Equatable, Sendable {
    case entry(id: String, title: String, seconds: Double, speakers: Int = 0)
    case batch(done: Int, failed: Int)
    case watchedFolders(files: Int, seconds: Double)
    /// A recording whose audio is saved but whose words failed.
    case failed(id: String, title: String)
    /// A file, a link or an entry being transcribed again that came to nothing, with the reason.
    case runFailed(name: String, reason: String)
    /// The queue stopped with files still waiting, for a reason that isn't theirs.
    case queueHeld(reason: String)
    /// Subtitles burned into a video, or why they aren't.
    case video(name: String, failure: String?)
    /// A press of the dictation key that couldn't start a take, with the reason; it opens Settings › Dictation.
    case dictationKeyRefused(message: String)
    /// New files a watched folder holds in the queue without transcribing them; Transcribe lets them run.
    case filesWaiting(folder: String, files: [URL])
    /// A model that was coming down is on this Mac.
    case modelReady(name: String)

    /// What a click on its notification opens. It travels in the notification, so a click never reads what is selected by then.
    enum Target: Equatable {
        case entry(String)
        case queue
        case library
        /// Whatever the window shows: the failure or the toast is already on it.
        case window
        case dictationSettings
        case modelSettings

        var rawValue: String {
            switch self {
            case .entry(let id): "entry:\(id)"
            case .queue: "queue"
            case .library: "library"
            case .window: "window"
            case .dictationSettings: "settings.dictation"
            case .modelSettings: "settings.localModels"
            }
        }

        init?(rawValue: String) {
            switch rawValue {
            case "queue": self = .queue
            case "library": self = .library
            case "window": self = .window
            case "settings.dictation": self = .dictationSettings
            case "settings.localModels": self = .modelSettings
            default:
                guard rawValue.hasPrefix("entry:") else { return nil }
                self = .entry(String(rawValue.dropFirst("entry:".count)))
            }
        }
    }

    var target: Target {
        switch self {
        case .entry(let id, _, _, _), .failed(let id, _): .entry(id)
        case .batch, .filesWaiting, .queueHeld: .queue
        case .runFailed, .video: .window
        case .watchedFolders: .library
        case .dictationKeyRefused: .dictationSettings
        case .modelReady: .modelSettings
        }
    }

    /// A batch is the run people walk away from, so it tells whatever its length; the rest must reach the minimum.
    func reachesMinimum(minutes: Int) -> Bool {
        switch self {
        case .batch, .failed, .runFailed, .queueHeld, .video, .dictationKeyRefused, .filesWaiting, .modelReady: true
        case .entry(_, _, let seconds, _), .watchedFolders(_, let seconds): seconds >= Double(minutes) * 60
        }
    }
}

/// Tells that a long transcription, a batch or a stretch of watched files has finished, or that a watched folder holds new files, while Parola is in the background; Open brings the result up.
@MainActor
final class FinishedNotifier: NSObject {
    nonisolated static let categoryID = "app.parola.finished"
    nonisolated static let entryCategoryID = "app.parola.finished.entry"
    nonisolated static let failedCategoryID = "app.parola.finished.failed"
    nonisolated static let waitingCategoryID = "app.parola.finished.waiting"
    nonisolated static let threadID = "app.parola.finished"
    nonisolated static let openActionID = "app.parola.finished.open"
    nonisolated static let copyActionID = "app.parola.finished.copy"
    nonisolated static let retryActionID = "app.parola.finished.retry"
    nonisolated static let transcribeActionID = "app.parola.finished.transcribe"
    nonisolated static let targetKey = "finishedTarget"
    nonisolated static let filesKey = "waitingFiles"
    nonisolated static let categoryIDs: Set<String> = [categoryID, entryCategoryID, failedCategoryID, waitingCategoryID]

    private weak var model: AppModel?
    private let center: any NotificationCenterGateway
    private let bringForward: @MainActor (AppModel) -> Void
    private let pasteboard: @MainActor () -> NSPasteboard
    private var askedForPermission = false
    private var posting: [Task<Void, Never>] = []
    private var postedIDs: [String] = []

    init(
        center: any NotificationCenterGateway,
        bringForward: @escaping @MainActor (AppModel) -> Void = { $0.bringMainWindowForward() },
        pasteboard: @escaping @MainActor () -> NSPasteboard = { .general }
    ) {
        self.center = center
        self.bringForward = bringForward
        self.pasteboard = pasteboard
    }

    /// Follows the model's finished runs from now on; notifications an earlier launch left behind go.
    func bind(_ model: AppModel) {
        self.model = model
        model.finishedNotifier = self
        center.register([Self.category(), Self.entryCategory(), Self.failedCategory(), Self.waitingCategory()], delegate: self)
        center.withdrawDelivered(inThread: Self.threadID)
    }

    func post(_ run: FinishedRun) {
        posting.append(Task { [weak self] in
            guard let self, await self.mayPost(), !Task.isCancelled, self.model?.appIsActive() == false else { return }
            let request = Self.request(for: run)
            self.center.post(request)
            self.postedIDs.append(request.identifier)
        })
    }

    /// Waits for the notifications still on their way to the center.
    func settled() async {
        let pending = posting
        posting = []
        for task in pending { await task.value }
    }

    /// Takes every one of its notifications out of Notification Center, as becoming active and a quit do.
    func withdraw() {
        for task in posting { task.cancel() }
        posting = []
        for id in postedIDs { center.withdraw(id) }
        postedIDs = []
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

    /// Open, or a click on the body, brings the run's own result up: the entry it made, the Queue for a batch, the Library for several files. Copy and Retry act on the entry the notification names, whatever is selected by then; Transcribe on the files it names.
    func respond(to action: String, target: String, files: [String] = []) {
        guard let model else { return }
        let parsed = FinishedRun.Target(rawValue: target)
        switch action {
        case Self.copyActionID:
            guard case .entry(let id)? = parsed else { return }
            let board = pasteboard()
            Task { await model.copySavedTake(id, to: board) }
        case Self.transcribeActionID:
            model.transcribeWaitingFiles(files.map { URL(fileURLWithPath: $0) })
        case Self.retryActionID:
            guard case .entry(let id)? = parsed, model.libraryEntry(id: id) != nil else { return }
            bringForward(model)
            Task { @MainActor in
                guard (try? await model.openEntry(id)) != nil else { return }
                model.transcribeLoadedEntry()
            }
        case Self.openActionID, UNNotificationDefaultActionIdentifier:
            bringForward(model)
            switch parsed {
            case .entry(let id)?:
                if model.libraryEntry(id: id) != nil { _ = model.loadEntry(id) } else { model.goHome() }
            case .queue?:
                model.openQueue()
            case .dictationSettings?:
                model.openSettings(route: .dictation)
            case .modelSettings?:
                model.openSettings(route: .localModels)
            case .window?:
                break
            case .library?, nil:
                model.goHome()
            }
        default:
            return
        }
    }

    nonisolated static func request(for run: FinishedRun, bundle: Bundle = .main) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = categoryID
        switch run {
        case .entry(_, let title, let seconds, let speakers):
            content.title = title
            content.body = entryBody(seconds: seconds, speakers: speakers, bundle: bundle)
            content.categoryIdentifier = entryCategoryID
        case .batch(let done, let failed):
            content.title = String(localized: "Queue finished", bundle: bundle)
            content.body = batchBody(done: done, failed: failed, bundle: bundle)
        case .watchedFolders(let files, _):
            content.title = String(localized: "Watched Folders", bundle: bundle)
            content.body = String(localized: "\(files) new files transcribed.", bundle: bundle)
        case .failed(_, let title):
            content.title = String(localized: "Couldn't transcribe “\(title)”", bundle: bundle)
            content.body = String(localized: "The audio is saved.", bundle: bundle)
            content.categoryIdentifier = failedCategoryID
            content.sound = .default
        case .runFailed(let name, let reason):
            content.title = String(localized: "Couldn't transcribe “\(name)”", bundle: bundle)
            content.body = reason
            content.sound = .default
        case .queueHeld(let reason):
            content.title = String(localized: "Queue paused", bundle: bundle)
            content.body = reason
            content.sound = .default
        case .video(let name, let failure):
            content.title = failure == nil
                ? String(localized: "Subtitles burned into \(name)", bundle: bundle)
                : String(localized: "Couldn't burn subtitles into \(name)", bundle: bundle)
            content.body = failure ?? ""
        case .dictationKeyRefused(let message):
            content.title = String(localized: "Dictation didn't start", bundle: bundle)
            content.body = message
        case .filesWaiting(let folder, let files):
            content.title = files.count == 1
                ? String(localized: "1 new file in \(folder)", bundle: bundle)
                : String(localized: "\(files.count) new files in \(folder)", bundle: bundle)
            content.body = String(localized: "Waiting in the queue.", bundle: bundle)
            content.categoryIdentifier = waitingCategoryID
        case .modelReady(let name):
            content.title = String(localized: "\(name) is ready.", bundle: bundle)
        }
        content.threadIdentifier = threadID
        content.userInfo = [targetKey: run.target.rawValue]
        if case .filesWaiting(_, let files) = run { content.userInfo[filesKey] = files.map(\.path) }
        return UNNotificationRequest(identifier: "\(threadID).\(UUID().uuidString)", content: content, trigger: nil)
    }

    /// What VoiceOver hears while Parola is in front, where no notification shows.
    nonisolated static func spoken(_ run: FinishedRun, bundle: Bundle = .main) -> String {
        let content = request(for: run, bundle: bundle).content
        if case .entry = run { return String(localized: "Transcription finished.", bundle: bundle) + " " + content.title }
        return [content.title, content.body].filter { !$0.isEmpty }.joined(separator: ". ")
    }

    /// "38 min · 3 speakers", with no words of the transcript: a notification can show on a locked screen.
    nonisolated static func entryBody(seconds: Double, speakers: Int, bundle: Bundle = .main) -> String {
        let parts = [
            LibraryRowFormat.duration(seconds, bundle: bundle),
            speakers > 1 ? String(localized: "\(speakers) speakers", bundle: bundle) : nil,
        ].compactMap { $0 }
        return parts.isEmpty ? String(localized: "Transcription finished.", bundle: bundle) : parts.joined(separator: " · ")
    }

    nonisolated static func batchBody(done: Int, failed: Int, bundle: Bundle = .main) -> String {
        if failed == 0 { return String(localized: "\(done) files transcribed.", bundle: bundle) }
        if done == 0 { return String(localized: "\(failed) files couldn't be transcribed.", bundle: bundle) }
        return String(localized: "\(done) files transcribed, \(failed) failed.", bundle: bundle)
    }

    private nonisolated static func openAction(bundle: Bundle) -> UNNotificationAction {
        UNNotificationAction(identifier: openActionID, title: String(localized: "Open", bundle: bundle), options: [.foreground])
    }

    nonisolated static func category(bundle: Bundle = .main) -> UNNotificationCategory {
        UNNotificationCategory(identifier: categoryID, actions: [openAction(bundle: bundle)], intentIdentifiers: [], options: [])
    }

    /// A finished recording opens, or copies its transcript without bringing Parola forward.
    nonisolated static func entryCategory(bundle: Bundle = .main) -> UNNotificationCategory {
        let copy = UNNotificationAction(identifier: copyActionID, title: String(localized: "Copy Transcript", bundle: bundle), options: [])
        return UNNotificationCategory(identifier: entryCategoryID, actions: [openAction(bundle: bundle), copy], intentIdentifiers: [], options: [])
    }

    /// Files a folder holds go to the queue's line without bringing Parola forward; a click on the body shows them.
    nonisolated static func waitingCategory(bundle: Bundle = .main) -> UNNotificationCategory {
        let transcribe = UNNotificationAction(identifier: transcribeActionID, title: String(localized: "Transcribe", bundle: bundle), options: [])
        return UNNotificationCategory(identifier: waitingCategoryID, actions: [transcribe], intentIdentifiers: [], options: [])
    }

    /// A failed recording tries again, which opens its entry.
    nonisolated static func failedCategory(bundle: Bundle = .main) -> UNNotificationCategory {
        let retry = UNNotificationAction(identifier: retryActionID, title: String(localized: "Retry", bundle: bundle), options: [.foreground])
        return UNNotificationCategory(identifier: failedCategoryID, actions: [retry, openAction(bundle: bundle)], intentIdentifiers: [], options: [])
    }
}

extension FinishedNotifier: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        guard Self.categoryIDs.contains(request.content.categoryIdentifier),
              let target = request.content.userInfo[Self.targetKey] as? String else { return }
        let files = request.content.userInfo[Self.filesKey] as? [String] ?? []
        await respond(to: response.actionIdentifier, target: target, files: files)
    }

    /// Parola is in front, where the Library already shows the result.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        []
    }
}
