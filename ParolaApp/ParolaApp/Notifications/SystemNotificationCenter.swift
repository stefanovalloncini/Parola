import AppKit
import os
import UserNotifications

/// What a notifier needs of the notification center; a test stands in for the system's.
@MainActor
protocol NotificationCenterGateway: AnyObject {
    func register(_ categories: [UNNotificationCategory], delegate: any UNUserNotificationCenterDelegate)
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization() async -> Bool
    func post(_ request: UNNotificationRequest)
    func withdraw(_ identifier: String)
    /// Takes out every delivered notification of one thread, also those an earlier launch left behind.
    func withdrawDelivered(inThread thread: String)
}

extension NotificationCenterGateway {
    func withdrawDelivered(inThread thread: String) {}
}

/// Which notifier owns each notification category, and every category registered so far.
struct NotificationRoutes {
    private struct WeakOwner {
        weak var value: (any UNUserNotificationCenterDelegate)?
    }

    private(set) var categories: [UNNotificationCategory] = []
    private var owners: [String: WeakOwner] = [:]

    mutating func register(_ added: [UNNotificationCategory], owner: any UNUserNotificationCenterDelegate) {
        for category in added {
            categories.removeAll { $0.identifier == category.identifier }
            categories.append(category)
            owners[category.identifier] = WeakOwner(value: owner)
        }
    }

    func owner(ofCategory identifier: String) -> (any UNUserNotificationCenterDelegate)? {
        owners[identifier]?.value
    }
}

/// The center's one delegate: each response and each presentation question goes to the notifier that registered the notification's category.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    private let routes = OSAllocatedUnfairLock(uncheckedState: NotificationRoutes())

    func register(_ categories: [UNNotificationCategory], owner: any UNUserNotificationCenterDelegate) -> Set<UNNotificationCategory> {
        routes.withLockUnchecked { routes in
            routes.register(categories, owner: owner)
            return Set(routes.categories)
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let category = response.notification.request.content.categoryIdentifier
        guard let owner = routes.withLockUnchecked({ $0.owner(ofCategory: category) }) else { return }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            owner.userNotificationCenter?(center, didReceive: response, withCompletionHandler: { done.resume() })
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let category = notification.request.content.categoryIdentifier
        guard let owner = routes.withLockUnchecked({ $0.owner(ofCategory: category) }) else { return [] }
        return await withCheckedContinuation { (answer: CheckedContinuation<UNNotificationPresentationOptions, Never>) in
            owner.userNotificationCenter?(center, willPresent: notification, withCompletionHandler: { answer.resume(returning: $0) })
        }
    }
}

/// The system's notification center, which only a launch that posts notifications for real reaches. `UNUserNotificationCenter` keeps its delegate weakly, so the app delegate holds this for the launch.
@MainActor
final class SystemNotificationCenter: NotificationCenterGateway {
    private let router = NotificationRouter()

    /// `setNotificationCategories` replaces the whole set, so every notifier's categories are kept and set together.
    func register(_ categories: [UNNotificationCategory], delegate: any UNUserNotificationCenterDelegate) {
        let center = UNUserNotificationCenter.current()
        center.setNotificationCategories(router.register(categories, owner: delegate))
        center.delegate = router
    }

    nonisolated func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    nonisolated func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func post(_ request: UNNotificationRequest) {
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    func withdraw(_ identifier: String) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    func withdrawDelivered(inThread thread: String) {
        let center = UNUserNotificationCenter.current()
        Task {
            let delivered = await center.deliveredNotifications()
            let ours = delivered.map(\.request).filter { $0.content.threadIdentifier == thread }.map(\.identifier)
            center.removeDeliveredNotifications(withIdentifiers: ours)
        }
    }
}
