import BackgroundTasks
import Foundation
import Observation
import ParolaCore
import UIKit
import UserNotifications

enum FileRunStop: Equatable, Sendable {
    case expired
    case tooHot
    case failed
    case byPerson
}

enum FileRunEnd {
    case saved(entryID: LibraryEntry.ID)
    case landed(entryID: LibraryEntry.ID, FileRunStop)
    case stopped(FileRunStop)
    case failed
    case cancelled
}

enum FileRunResult {
    case saved(LibraryEntry)
    case landed(LibraryEntry)
    case stopped
    case failed(transient: Bool)
    case cancelled
    case blocked
}

@MainActor
protocol FileRunObserving: AnyObject {
    func fileRunBegan(runID: Int, name: String, onStop: @escaping @MainActor (FileRunStop) -> Void)
    func fileRunReady(runID: Int, duration: Double?)
    func fileRunProgress(runID: Int, fraction: Double)
    func fileRunEnded(runID: Int, end: FileRunEnd)
}

struct DeviceConditions: Equatable {
    var lowPowerMode: Bool
    var batteryLevel: Float
    var isCharging: Bool
    var thermalState: ProcessInfo.ThermalState
}

enum BackgroundRunPolicy {
    static let shortRunSeconds = 30.0

    /// A battery level of -1 means the system doesn't know it; that never blocks a run.
    static func allowsContinuation(_ conditions: DeviceConditions) -> Bool {
        let low = conditions.batteryLevel >= 0 && conditions.batteryLevel < 0.2
        return !(conditions.lowPowerMode && low && !conditions.isCharging)
    }

    static func mustStop(thermalState: ProcessInfo.ThermalState) -> Bool {
        thermalState == .critical
    }
}

@MainActor
protocol ContinuedTaskHandle: AnyObject, Sendable {
    var identifier: String { get }
    var progress: Progress { get }
    func setExpirationHandler(_ handler: @escaping @Sendable () -> Void)
    func complete(success: Bool)
}

/// The system's scheduler as the submitter needs it: a launch handler can only be registered for one exact identifier.
@MainActor
protocol ContinuedTaskScheduling: AnyObject {
    func register(identifier: String, launch: @escaping @MainActor (any ContinuedTaskHandle) -> Void) -> Bool
    func submit(identifier: String, title: String, subtitle: String) throws
    func cancel(identifier: String)
}

@MainActor
protocol ContinuedProcessing: AnyObject {
    func submit(
        identifier: String, title: String, subtitle: String,
        launch: @escaping @MainActor (any ContinuedTaskHandle) -> Void
    ) throws
    func cancel(identifier: String)
}

/// iOS raises an uncatchable exception when a task is submitted without a launch handler for its exact identifier, so registering and submitting only happen together here.
@MainActor
final class ContinuedProcessingSubmitter: ContinuedProcessing {
    struct NotRegistered: Error {}

    private let scheduler: any ContinuedTaskScheduling

    init(scheduler: any ContinuedTaskScheduling = SystemTaskScheduler()) {
        self.scheduler = scheduler
    }

    func submit(
        identifier: String, title: String, subtitle: String,
        launch: @escaping @MainActor (any ContinuedTaskHandle) -> Void
    ) throws {
        guard scheduler.register(identifier: identifier, launch: launch) else { throw NotRegistered() }
        try scheduler.submit(identifier: identifier, title: title, subtitle: subtitle)
    }

    func cancel(identifier: String) {
        scheduler.cancel(identifier: identifier)
    }
}

/// Keeps the app running for the half minute or so iOS allows after it leaves the screen, until `end`.
@MainActor
final class BackgroundTime {
    private var task = UIBackgroundTaskIdentifier.invalid

    init(named name: String) {
        // iOS kills an app that lets the time run out without ending it, so the handler holds on to this.
        task = UIApplication.shared.beginBackgroundTask(withName: name) { self.end() }
    }

    func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

struct RunNotification: Equatable {
    var title: String
    var body: String
    var entryID: LibraryEntry.ID?
}

@MainActor
protocol RunNotifying: AnyObject {
    func requestAuthorizationIfNeeded() async
    func post(_ notification: RunNotification)
}

/// One continued-processing task covers every file run of a batch: a single run, or the Inbox queue present when it was opened.
@MainActor
@Observable
final class BackgroundRunController: FileRunObserving {
    nonisolated static let identifierPrefix = "app.parola.ParolaiOS.transcribe."

    private struct Outcome {
        var name: String
        var end: FileRunEnd
    }

    private struct Batch {
        let id = identifierPrefix + UUID().uuidString
        var total: Int
        var isExplicit: Bool
        var done = 0
        var currentRun: Int?
        var currentName = ""
        var currentFraction = 0.0
        var reported = 0.0
        var onStop: (@MainActor (FileRunStop) -> Void)?
        var handle: (any ContinuedTaskHandle)?
        var isSubmitted = false
        var stopped = false
        var outcomes: [Outcome] = []
    }

    private(set) var foregroundOnlyNote: String?
    /// How long a long file takes, while it may go on in the background.
    private(set) var timeNote: String?

    @ObservationIgnored var processing: any ContinuedProcessing = UnavailableProcessing()
    @ObservationIgnored var notifier: (any RunNotifying)?
    @ObservationIgnored var conditions: @MainActor () -> DeviceConditions = BackgroundRunController.currentConditions
    @ObservationIgnored var isForeground: @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }
    @ObservationIgnored var modelIsInstalled: @MainActor () -> Bool = { true }
    @ObservationIgnored var timeNoteFor: @MainActor (Double) -> String? = { _ in nil }
    @ObservationIgnored private var batch: Batch?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    func start(processing: any ContinuedProcessing, notifier: any RunNotifying) {
        self.processing = processing
        self.notifier = notifier
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stopIfTooHot() }
            },
            center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.thermalStateChanged() }
            },
        ]
    }

    var batchHasStopped: Bool { batch?.stopped == true }

    func beginBatch(count: Int) {
        if var running = batch, running.currentRun != nil {
            running.total += max(count, 1)
            running.isExplicit = true
            batch = running
            return
        }
        closeBatch(notify: false)
        batch = Batch(total: max(count, 1), isExplicit: true)
    }

    func skipItem() {
        guard batch?.isExplicit == true, let total = batch?.total, total > (batch?.done ?? 0) + 1 else { return }
        batch?.total -= 1
    }

    func endBatch() {
        guard batch?.isExplicit == true else { return }
        if batch?.currentRun != nil {
            batch?.isExplicit = false
            return
        }
        closeBatch(notify: true)
    }

    func fileRunBegan(runID: Int, name: String, onStop: @escaping @MainActor (FileRunStop) -> Void) {
        if batch == nil || (batch?.isExplicit == false && batch?.currentRun != nil) {
            closeBatch(notify: false)
            batch = Batch(total: 1, isExplicit: false)
        }
        batch?.currentRun = runID
        batch?.currentName = name
        batch?.currentFraction = 0
        batch?.onStop = onStop
    }

    func fileRunReady(runID: Int, duration: Double?) {
        guard let current = batch, current.currentRun == runID, !current.isSubmitted else { return }
        if current.total == 1, let duration, duration < BackgroundRunPolicy.shortRunSeconds, modelIsInstalled() { return }
        batch?.isSubmitted = true
        guard BackgroundRunPolicy.allowsContinuation(conditions()) else {
            foregroundOnlyNote = String(localized: "The battery is low, so this won't keep going in the background. Keep Parola open until it finishes.")
            return
        }
        let title = current.total == 1
            ? String(localized: "Transcribing \(current.currentName)")
            : String(localized: "Transcribing \(current.total) recordings")
        do {
            try processing.submit(
                identifier: current.id,
                title: title,
                subtitle: String(localized: "Running in the background"),
                launch: { [weak self] handle in self?.launched(handle) }
            )
            if current.total == 1, let duration, modelIsInstalled() { timeNote = timeNoteFor(duration) }
            Task { await notifier?.requestAuthorizationIfNeeded() }
        } catch {
            foregroundOnlyNote = String(localized: "This won't keep going in the background. Keep Parola open until it finishes.")
        }
    }

    func fileRunProgress(runID: Int, fraction: Double) {
        guard var current = batch, current.currentRun == runID else { return }
        current.currentFraction = min(max(fraction, 0), 1)
        let overall = (Double(current.done) + current.currentFraction) / Double(current.total)
        current.reported = max(current.reported, overall)
        batch = current
        current.handle?.progress.completedUnitCount = Int64(current.reported * 1000)
    }

    func fileRunEnded(runID: Int, end: FileRunEnd) {
        guard var current = batch, current.currentRun == runID else { return }
        current.outcomes.append(Outcome(name: current.currentName, end: end))
        current.currentRun = nil
        current.onStop = nil
        current.currentFraction = 0
        if case .failed = end {} else if case .cancelled = end {} else { current.done += 1 }
        batch = current
        if !current.isExplicit { closeBatch(notify: true) }
    }

    func launched(_ handle: any ContinuedTaskHandle) {
        guard var current = batch, current.id == handle.identifier else {
            handle.complete(success: false)
            return
        }
        handle.progress.totalUnitCount = 1000
        handle.progress.completedUnitCount = Int64(current.reported * 1000)
        handle.setExpirationHandler { [weak self] in
            Task { @MainActor in self?.expired(handle) }
        }
        current.handle = handle
        batch = current
    }

    func expired(_ handle: any ContinuedTaskHandle) {
        guard batch?.id == handle.identifier else { return handle.complete(success: false) }
        stopBatch(.expired)
    }

    /// A completed task lets iOS suspend the app, so it stays open until the run has saved its audio, but only for as long as iOS waits for an answer.
    private func stopBatch(_ reason: FileRunStop) {
        guard let current = batch else { return }
        batch?.stopped = true
        current.onStop?(reason)
        guard let handle = current.handle else { return }
        guard current.currentRun != nil else {
            batch?.handle = nil
            return handle.complete(success: false)
        }
        Task {
            try? await Task.sleep(for: Self.savingLimit)
            guard batch?.id == current.id, batch?.handle != nil else { return }
            batch?.handle = nil
            handle.complete(success: false)
        }
    }

    private static let savingLimit = Duration.seconds(5)

    func thermalStateChanged() {
        guard !isForeground() else { return }
        stopIfTooHot()
    }

    private func stopIfTooHot() {
        guard let current = batch, current.isSubmitted,
              BackgroundRunPolicy.mustStop(thermalState: conditions().thermalState) else { return }
        stopBatch(.tooHot)
    }

    private func closeBatch(notify: Bool) {
        guard let finished = batch else { return }
        batch = nil
        foregroundOnlyNote = nil
        timeNote = nil
        let succeeded = finished.currentRun == nil && !finished.outcomes.contains { outcome in
            switch outcome.end {
            case .saved: false
            default: true
            }
        }
        defer { finished.handle?.complete(success: succeeded) }
        if finished.isSubmitted, finished.handle == nil, !finished.stopped { processing.cancel(identifier: finished.id) }
        guard notify, !isForeground(), let note = Self.notification(for: finished.outcomes.map { ($0.name, $0.end) }) else { return }
        notifier?.post(note)
    }

    static func notification(for outcomes: [(name: String, end: FileRunEnd)]) -> RunNotification? {
        for outcome in outcomes {
            switch outcome.end {
            case .landed(_, .byPerson): continue
            case .landed(let id, let reason): return stoppedNotification(name: outcome.name, reason: reason, entryID: id)
            case .stopped: return RunNotification(title: "Parola", body: String(localized: "Couldn't transcribe \(outcome.name)."), entryID: nil)
            default: continue
            }
        }
        let saved = outcomes.compactMap { outcome -> (String, LibraryEntry.ID)? in
            if case .saved(let id) = outcome.end { return (outcome.name, id) }
            return nil
        }
        if saved.count == 1, let only = saved.first {
            return RunNotification(
                title: String(localized: "\(only.0) is ready"),
                body: String(localized: "Open the transcript."),
                entryID: only.1
            )
        }
        if saved.count > 1 {
            return RunNotification(
                title: String(localized: "\(saved.count) recordings are ready"),
                body: String(localized: "Open Parola to read them."),
                entryID: nil
            )
        }
        if let failed = outcomes.first(where: { if case .failed = $0.end { true } else { false } }) {
            return RunNotification(title: "Parola", body: String(localized: "Couldn't transcribe \(failed.name)."), entryID: nil)
        }
        return nil
    }

    static func stoppedNotification(name: String, reason: FileRunStop, entryID: LibraryEntry.ID?) -> RunNotification {
        switch reason {
        case .expired:
            RunNotification(
                title: "Parola",
                body: String(localized: "Transcription of \(name) stopped. It's in your library: open it and tap Transcribe."),
                entryID: entryID
            )
        case .tooHot:
            RunNotification(
                title: "Parola",
                body: String(localized: "Stopped to let the phone cool down. \(name) is in your library: open it and tap Transcribe."),
                entryID: entryID
            )
        case .failed, .byPerson:
            RunNotification(
                title: "Parola",
                body: String(localized: "Couldn't transcribe \(name). It's in your library: open it and tap Transcribe."),
                entryID: entryID
            )
        }
    }

    static func currentConditions() -> DeviceConditions {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        return DeviceConditions(
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            batteryLevel: device.batteryLevel,
            isCharging: device.batteryState == .charging || device.batteryState == .full,
            thermalState: ProcessInfo.processInfo.thermalState
        )
    }
}

@MainActor
private final class UnavailableProcessing: ContinuedProcessing {
    struct Unavailable: Error {}
    func submit(
        identifier: String, title: String, subtitle: String,
        launch: @escaping @MainActor (any ContinuedTaskHandle) -> Void
    ) throws { throw Unavailable() }
    func cancel(identifier: String) {}
}

@MainActor
final class SystemTaskScheduler: ContinuedTaskScheduling {
    func register(identifier: String, launch: @escaping @MainActor (any ContinuedTaskHandle) -> Void) -> Bool {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            guard let task = task as? BGContinuedProcessingTask else { return }
            MainActor.assumeIsolated { launch(SystemTaskHandle(task: task)) }
        }
    }

    func submit(identifier: String, title: String, subtitle: String) throws {
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
        request.strategy = .fail
        try BGTaskScheduler.shared.submit(request)
    }

    func cancel(identifier: String) {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }
}

@MainActor
private final class SystemTaskHandle: ContinuedTaskHandle {
    private let task: BGContinuedProcessingTask
    init(task: BGContinuedProcessingTask) { self.task = task }
    var identifier: String { task.identifier }
    var progress: Progress { task.progress }
    func setExpirationHandler(_ handler: @escaping @Sendable () -> Void) { task.expirationHandler = handler }
    func complete(success: Bool) { task.setTaskCompleted(success: success) }
}

@MainActor
final class SystemRunNotifier: NSObject, RunNotifying, UNUserNotificationCenterDelegate {
    private nonisolated static let entryKey = "entryID"
    var onOpenEntry: (@MainActor (LibraryEntry.ID) -> Void)?

    func install() {
        UNUserNotificationCenter.current().delegate = self
        // One set for a take that ended with the app.
        setPauseNotice(nil)
    }

    private static let pauseNoticeID = "take-paused"
    private static let pauseNoticeDelay: TimeInterval = 60

    /// Shows `body` in a minute unless it is taken back first, by nil, which also clears one already shown.
    func setPauseNotice(_ body: String?) {
        let center = UNUserNotificationCenter.current()
        guard let body else {
            center.removePendingNotificationRequests(withIdentifiers: [Self.pauseNoticeID])
            center.removeDeliveredNotifications(withIdentifiers: [Self.pauseNoticeID])
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "Parola"
        content.body = body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: Self.pauseNoticeDelay, repeats: false)
        center.add(UNNotificationRequest(identifier: Self.pauseNoticeID, content: content, trigger: trigger))
    }

    func requestAuthorizationIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    func post(_ notification: RunNotification) {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.sound = .default
        if let entryID = notification.entryID { content.userInfo = [Self.entryKey: entryID] }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // Not the async forms: those answer the system on a background thread, and UIKit ends the app for that.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let id = response.notification.request.content.userInfo[Self.entryKey] as? String {
            Task { @MainActor in onOpenEntry?(id) }
        }
        completionHandler()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([])
    }
}
