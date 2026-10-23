import AppKit
import ParolaCore
import UserNotifications

/// One run that has finished, and what its notification opens.
enum FinishedRun: Equatable, Sendable {
    case entry(id: String, title: String, seconds: Double)
    case batch(done: Int, failed: Int)
    case watchedFolders(files: Int, seconds: Double)

    /// What a click on its notification opens. It travels in the notification, so a click never reads what is selected by then.
    enum Target: Equatable {
        case entry(String)
        case queue
        case library

        var rawValue: String {
            switch self {
            case .entry(let id): "entry:\(id)"
            case .queue: "queue"
            case .library: "library"
            }
        }

        init?(rawValue: String) {
            switch rawValue {
            case "queue": self = .queue
            case "library": self = .library
            default:
                guard rawValue.hasPrefix("entry:") else { return nil }
                self = .entry(String(rawValue.dropFirst("entry:".count)))
            }
        }
    }

    var target: Target {
        switch self {
        case .entry(let id, _, _): .entry(id)
        case .batch: .queue
        case .watchedFolders: .library
        }
    }

    /// A batch is the run people walk away from, so it tells whatever its length; the rest must reach the minimum.
    func reachesMinimum(minutes: Int) -> Bool {
        switch self {
        case .batch: true
        case .entry(_, _, let seconds), .watchedFolders(_, let seconds): seconds >= Double(minutes) * 60
        }
    }
}

/// Tells that a long transcription, a batch or a stretch of watched files has finished while Parola is in the background; Open brings the result up.
@MainActor
final class FinishedNotifier: NSObject {
    nonisolated static let categoryID = "app.parola.finished"
    nonisolated static let threadID = "app.parola.finished"
    nonisolated static let openActionID = "app.parola.finished.open"
    nonisolated static let targetKey = "finishedTarget"

    private weak var model: AppModel?
    private let center: any NotificationCenterGateway
    private let bringForward: @MainActor (AppModel) -> Void
    private var askedForPermission = false
    private var posting: [Task<Void, Never>] = []
    private var postedIDs: [String] = []

    init(
        center: any NotificationCenterGateway,
        bringForward: @escaping @MainActor (AppModel) -> Void = { $0.bringMainWindowForward() }
    ) {
        self.center = center
        self.bringForward = bringForward
    }

    /// Follows the model's finished runs from now on; notifications an earlier launch left behind go.
    func bind(_ model: AppModel) {
        self.model = model
        model.finishedNotifier = self
        center.register([Self.category()], delegate: self)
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

    /// Open, or a click on the body, brings the run's own result up: the entry it made, the Queue for a batch, the Library for several files.
    func respond(to action: String, target: String) {
        guard let model, action == Self.openActionID || action == UNNotificationDefaultActionIdentifier else { return }
        bringForward(model)
        switch FinishedRun.Target(rawValue: target) {
        case .entry(let id)?:
            if model.libraryEntry(id: id) != nil { _ = model.loadEntry(id) } else { model.goHome() }
        case .queue?:
            model.openQueue()
        case .library?, nil:
            model.goHome()
        }
    }

    nonisolated static func request(for run: FinishedRun, bundle: Bundle = .main) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        switch run {
        case .entry(_, let title, _):
            content.title = title
            content.body = String(localized: "Transcription finished.", bundle: bundle)
        case .batch(let done, let failed):
            content.title = String(localized: "Batch finished", bundle: bundle)
            content.body = batchBody(done: done, failed: failed, bundle: bundle)
        case .watchedFolders(let files, _):
            content.title = String(localized: "Watched Folders", bundle: bundle)
            content.body = String(localized: "\(files) new files transcribed.", bundle: bundle)
        }
        content.categoryIdentifier = categoryID
        content.threadIdentifier = threadID
        content.userInfo = [targetKey: run.target.rawValue]
        return UNNotificationRequest(identifier: "\(threadID).\(UUID().uuidString)", content: content, trigger: nil)
    }

    nonisolated static func batchBody(done: Int, failed: Int, bundle: Bundle = .main) -> String {
        if failed == 0 { return String(localized: "\(done) files transcribed.", bundle: bundle) }
        if done == 0 { return String(localized: "\(failed) files couldn't be transcribed.", bundle: bundle) }
        return String(localized: "\(done) files transcribed, \(failed) failed.", bundle: bundle)
    }

    nonisolated static func category(bundle: Bundle = .main) -> UNNotificationCategory {
        let open = UNNotificationAction(identifier: openActionID, title: String(localized: "Open", bundle: bundle), options: [.foreground])
        return UNNotificationCategory(identifier: categoryID, actions: [open], intentIdentifiers: [], options: [])
    }
}

extension FinishedNotifier: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        guard request.content.categoryIdentifier == Self.categoryID,
              let target = request.content.userInfo[Self.targetKey] as? String else { return }
        await respond(to: response.actionIdentifier, target: target)
    }

    /// Parola is in front, where the Library already shows the result.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        []
    }
}
