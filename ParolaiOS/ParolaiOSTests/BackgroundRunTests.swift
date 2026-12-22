import Foundation
import Testing
@testable import Parola
import ParolaCore

@MainActor
private final class FakeProcessing: ContinuedProcessing {
    private(set) var submitted: [(id: String, title: String)] = []
    private var launches: [String: @MainActor (any ContinuedTaskHandle) -> Void] = [:]
    func submit(
        identifier: String, title: String, subtitle: String,
        launch: @escaping @MainActor (any ContinuedTaskHandle) -> Void
    ) throws {
        submitted.append((identifier, title))
        launches[identifier] = launch
    }
    private(set) var cancelled: [String] = []
    func cancel(identifier: String) { cancelled.append(identifier) }
    func start(_ handle: FakeHandle) { launches[handle.identifier]?(handle) }
}

@MainActor
private final class FakeHandle: ContinuedTaskHandle {
    let identifier: String
    let progress = Progress()
    private(set) var completed: Bool?
    private var expiration: (@Sendable () -> Void)?
    init(identifier: String) { self.identifier = identifier }
    func setExpirationHandler(_ handler: @escaping @Sendable () -> Void) { expiration = handler }
    func complete(success: Bool) { completed = success }
    func expire() { expiration?() }
}

@MainActor
private final class FakeNotifier: RunNotifying {
    private(set) var posted: [RunNotification] = []
    private(set) var authorizationRequests = 0
    func requestAuthorizationIfNeeded() async { authorizationRequests += 1 }
    func post(_ notification: RunNotification) { posted.append(notification) }
}

@MainActor
private final class FakeScheduler: ContinuedTaskScheduling {
    var registers = true
    private(set) var registered: Set<String> = []
    private(set) var submittedWithoutHandler: [String] = []
    private(set) var submitted: [String] = []
    func register(identifier: String, launch: @escaping @MainActor (any ContinuedTaskHandle) -> Void) -> Bool {
        guard registers else { return false }
        registered.insert(identifier)
        return true
    }
    func submit(identifier: String, title: String, subtitle: String) throws {
        if !registered.contains(identifier) { submittedWithoutHandler.append(identifier) }
        submitted.append(identifier)
    }
    func cancel(identifier: String) {}
}

@Suite("Background file runs")
@MainActor
struct BackgroundRunTests {
    private func conditions(lowPower: Bool = false, level: Float = 0.8, charging: Bool = false, thermal: ProcessInfo.ThermalState = .nominal) -> DeviceConditions {
        DeviceConditions(lowPowerMode: lowPower, batteryLevel: level, isCharging: charging, thermalState: thermal)
    }

    @Test("Low Power Mode keeps a run in the foreground only under 20% and off the charger")
    func batteryRule() {
        #expect(!BackgroundRunPolicy.allowsContinuation(conditions(lowPower: true, level: 0.19)))
        #expect(BackgroundRunPolicy.allowsContinuation(conditions(lowPower: true, level: 0.19, charging: true)))
        #expect(BackgroundRunPolicy.allowsContinuation(conditions(lowPower: true, level: 0.2)))
        #expect(BackgroundRunPolicy.allowsContinuation(conditions(lowPower: false, level: 0.05)))
        #expect(BackgroundRunPolicy.allowsContinuation(conditions(lowPower: true, level: -1)))
    }

    @Test("Only a critical thermal state stops a run")
    func thermalRule() {
        #expect(BackgroundRunPolicy.mustStop(thermalState: .critical))
        #expect(!BackgroundRunPolicy.mustStop(thermalState: .serious))
    }

    @Test("A task is only ever submitted after its own identifier is registered")
    func submitterRegistersFirst() throws {
        let scheduler = FakeScheduler()
        let submitter = ContinuedProcessingSubmitter(scheduler: scheduler)

        try submitter.submit(identifier: "app.parola.ParolaiOS.transcribe.A", title: "t", subtitle: "s", launch: { _ in })

        #expect(scheduler.submitted == ["app.parola.ParolaiOS.transcribe.A"])
        #expect(scheduler.submittedWithoutHandler.isEmpty)
    }

    @Test("A refused registration means nothing is submitted")
    func submitterStopsWhenRegistrationFails() {
        let scheduler = FakeScheduler()
        scheduler.registers = false
        let submitter = ContinuedProcessingSubmitter(scheduler: scheduler)

        #expect(throws: ContinuedProcessingSubmitter.NotRegistered.self) {
            try submitter.submit(identifier: "app.parola.ParolaiOS.transcribe.B", title: "t", subtitle: "s", launch: { _ in })
        }
        #expect(scheduler.submitted.isEmpty)
    }

    @MainActor private struct ControllerRig {
        let controller = BackgroundRunController()
        let processing = FakeProcessing()
        let notifier = FakeNotifier()
        init(conditions: DeviceConditions) {
            controller.isForeground = { false }
            controller.conditions = { conditions }
            controller.start(processing: processing, notifier: notifier)
        }
    }

    private func runOnce(_ rig: ControllerRig, id: Int, name: String, duration: Double? = nil) {
        rig.controller.fileRunBegan(runID: id, name: name, onStop: { _ in })
        rig.controller.fileRunReady(runID: id, duration: duration)
    }

    @Test("A run that replaces another completes the old task and the old run's end leaves the new one alone")
    func replacedRunKeepsItsOwnTask() throws {
        let rig = ControllerRig(conditions: conditions())
        runOnce(rig, id: 1, name: "One")
        let first = FakeHandle(identifier: try #require(rig.processing.submitted.last).id)
        rig.processing.start(first)
        runOnce(rig, id: 2, name: "Two")
        let second = FakeHandle(identifier: try #require(rig.processing.submitted.last).id)
        rig.processing.start(second)
        #expect(first.completed == false)

        rig.controller.fileRunEnded(runID: 1, end: .cancelled)
        #expect(second.completed == nil)
        rig.controller.fileRunEnded(runID: 2, end: .saved(entryID: "e2"))

        #expect(second.completed == true)
        #expect(rig.notifier.posted.count == 1)
    }

    @Test("An Inbox batch that opens while a file run is in flight joins it, and the run keeps its task and notification")
    func batchJoinsRunInFlight() throws {
        let rig = ControllerRig(conditions: conditions())
        runOnce(rig, id: 1, name: "Long")
        let handle = FakeHandle(identifier: try #require(rig.processing.submitted.last).id)
        rig.processing.start(handle)

        rig.controller.beginBatch(count: 1)
        rig.controller.skipItem()
        rig.controller.endBatch()
        #expect(handle.completed == nil)

        rig.controller.fileRunEnded(runID: 1, end: .saved(entryID: "e1"))

        #expect(handle.completed == true)
        #expect(rig.notifier.posted.count == 1)
        #expect(rig.notifier.posted.first?.entryID == "e1")
        #expect(rig.processing.submitted.count == 1)
    }

    @Test("Open in Parola replacing an Inbox run leaves the new run its task and its notification")
    func replacingAnInboxRun() throws {
        let rig = ControllerRig(conditions: conditions())
        rig.controller.beginBatch(count: 2)
        runOnce(rig, id: 1, name: "Shared")
        let handle = FakeHandle(identifier: try #require(rig.processing.submitted.last).id)
        rig.processing.start(handle)
        rig.controller.fileRunBegan(runID: 2, name: "Opened", onStop: { _ in })
        rig.controller.fileRunReady(runID: 2, duration: nil)

        rig.controller.fileRunEnded(runID: 1, end: .cancelled)
        rig.controller.endBatch()
        #expect(handle.completed == nil)
        rig.controller.fileRunEnded(runID: 2, end: .saved(entryID: "e2"))

        #expect(handle.completed != nil)
        #expect(rig.notifier.posted.count == 1)
        #expect(rig.notifier.posted.first?.entryID == "e2")
        #expect(rig.processing.submitted.count == 1)
    }

    @Test("When the batch task expires between items the drain is told to stop")
    func expiryBetweenItems() throws {
        let rig = ControllerRig(conditions: conditions())
        rig.controller.beginBatch(count: 2)
        runOnce(rig, id: 1, name: "A")
        let handle = FakeHandle(identifier: try #require(rig.processing.submitted.last).id)
        rig.processing.start(handle)
        rig.controller.fileRunEnded(runID: 1, end: .saved(entryID: "e1"))

        rig.controller.expired(handle)

        #expect(rig.controller.batchHasStopped)
    }

    @Test("An expired task stays open until its run has saved the audio")
    func expiryWaitsForTheAudio() throws {
        let rig = ControllerRig(conditions: conditions())
        runOnce(rig, id: 1, name: "One")
        let handle = FakeHandle(identifier: try #require(rig.processing.submitted.last).id)
        rig.processing.start(handle)

        rig.controller.expired(handle)
        #expect(handle.completed == nil)
        rig.controller.fileRunEnded(runID: 1, end: .landed(entryID: "e1", .expired))

        #expect(handle.completed == false)
        #expect(rig.notifier.posted.first?.entryID == "e1")
    }

    @Test("An expiry completes the task it belongs to even when another batch is open")
    func expiryCompletesOwnHandle() throws {
        let rig = ControllerRig(conditions: conditions())
        runOnce(rig, id: 1, name: "One")
        let old = FakeHandle(identifier: try #require(rig.processing.submitted.last).id)
        rig.processing.start(old)
        runOnce(rig, id: 2, name: "Two")

        rig.controller.expired(old)

        #expect(old.completed == false)
    }

    @Test("One task and one notification cover the whole Inbox queue")
    func batchSharesOneTask() throws {
        let rig = ControllerRig(conditions: conditions())
        rig.controller.beginBatch(count: 3)
        let handle = FakeHandle(identifier: "")
        for id in 1...3 {
            runOnce(rig, id: id, name: "Memo \(id)")
            if id == 1 {
                let submitted = try #require(rig.processing.submitted.last)
                #expect(submitted.title.contains("3"))
                rig.processing.start(FakeHandle(identifier: submitted.id))
            }
            rig.controller.fileRunProgress(runID: id, fraction: 0.5)
            rig.controller.fileRunEnded(runID: id, end: .saved(entryID: "e\(id)"))
        }
        #expect(rig.processing.submitted.count == 1)
        #expect(rig.notifier.posted.isEmpty)

        rig.controller.endBatch()

        #expect(rig.notifier.posted.count == 1)
        #expect(rig.notifier.posted.first?.title.contains("3") == true)
        _ = handle
    }

    @Test("Progress across a batch is items done plus the current fraction, and never goes back")
    func batchProgress() throws {
        let rig = ControllerRig(conditions: conditions())
        rig.controller.beginBatch(count: 2)
        runOnce(rig, id: 1, name: "A")
        let handle = FakeHandle(identifier: try #require(rig.processing.submitted.last).id)
        rig.processing.start(handle)

        rig.controller.fileRunProgress(runID: 1, fraction: 0.5)
        #expect(handle.progress.completedUnitCount == 250)
        rig.controller.fileRunProgress(runID: 1, fraction: 0.2)
        #expect(handle.progress.completedUnitCount == 250)
        rig.controller.fileRunEnded(runID: 1, end: .saved(entryID: "e"))
        runOnce(rig, id: 2, name: "B")
        rig.controller.fileRunProgress(runID: 2, fraction: 0.5)
        #expect(handle.progress.completedUnitCount == 750)
    }

    @Test("Notification permission is asked in the foreground when the first run starts")
    func permissionAtStart() async throws {
        let rig = ControllerRig(conditions: conditions())
        runOnce(rig, id: 1, name: "A")
        try await pollUntil { rig.notifier.authorizationRequests == 1 }
    }

    @Test("A low, unplugged phone in Low Power Mode never asks for a background task")
    func lowBatteryStaysForeground() {
        let rig = ControllerRig(conditions: conditions(lowPower: true, level: 0.1))
        runOnce(rig, id: 1, name: "A")

        #expect(rig.processing.submitted.isEmpty)
        #expect(rig.controller.foregroundOnlyNote != nil)
    }

    private struct CoordinatorRig {
        let root: URL
        let library: LibraryStore
        let coordinator: TranscriptionCoordinator
        let controller: BackgroundRunController
        let processing = FakeProcessing()
        let notifier = FakeNotifier()
    }

    private func makeCoordinatorRig(conditions: DeviceConditions) throws -> CoordinatorRig {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-bg-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = LibraryStore(libraryURL: root.appendingPathComponent("library", isDirectory: true))
        let settings = UserSettings(defaults: temporaryDefaults())
        let coordinator = TranscriptionCoordinator(library: library, settings: settings)
        coordinator.transcribeFile = { _, _, _ in
            try await Task.sleep(for: .seconds(600))
            throw CancellationError()
        }
        let controller = BackgroundRunController()
        controller.isForeground = { false }
        controller.conditions = { conditions }
        let rig = CoordinatorRig(root: root, library: library, coordinator: coordinator, controller: controller)
        controller.start(processing: rig.processing, notifier: rig.notifier)
        coordinator.runObserver = controller
        return rig
    }

    private func longAudio(in folder: URL, name: String = "Interview.wav") throws -> URL {
        try TestAudio.writeWav(samples: 16_000 * 40, named: name, in: folder)
    }

    @Test("When the system ends the task, the run stops and the audio lands as an untranscribed entry", .timeLimit(.minutes(1)))
    func expiryKeepsTheAudio() async throws {
        let rig = try makeCoordinatorRig(conditions: conditions())
        let source = try longAudio(in: rig.root)
        let run = Task { await rig.coordinator.transcribeImportedFile(at: source) }
        try await pollUntil { !rig.processing.submitted.isEmpty }
        let submitted = try #require(rig.processing.submitted.first)
        #expect(submitted.title.contains("Interview"))
        let handle = FakeHandle(identifier: submitted.id)
        rig.processing.start(handle)

        handle.expire()
        let result = await run.value

        guard case .landed(let entry) = result else { Issue.record("expected a landed run, got \(result)"); return }
        #expect(FileManager.default.fileExists(atPath: source.path))
        let loaded = try await rig.library.load(entry.id)
        #expect(loaded.document.transcript.segments.isEmpty)
        #expect(loaded.document.audioURL != nil)
        #expect(await rig.library.list().count == 1)
        #expect(handle.completed == false)
        #expect(rig.notifier.posted.first?.body.contains("Interview") == true)
        #expect(rig.notifier.posted.first?.entryID == entry.id)
        #expect(rig.coordinator.phase == .idle)
    }

    @Test("A stopped Open in Parola run keeps its copy as an entry", .timeLimit(.minutes(1)))
    func stoppedImportKeepsTheCopy() async throws {
        let rig = try makeCoordinatorRig(conditions: conditions())
        let original = try longAudio(in: rig.root)
        let copy = TranscriptionCoordinator.importCopyURL(for: original)
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: original, to: copy)
        let run = Task { await rig.coordinator.transcribeImportedFile(at: copy) }
        try await pollUntil { !rig.processing.submitted.isEmpty }
        let handle = FakeHandle(identifier: try #require(rig.processing.submitted.first).id)
        rig.processing.start(handle)

        handle.expire()
        let result = await run.value

        guard case .landed(let entry) = result else { Issue.record("expected a landed run, got \(result)"); return }
        let loaded = try await rig.library.load(entry.id)
        #expect(loaded.document.audioURL != nil)
        #expect(loaded.document.transcript.segments.isEmpty)
    }

    @Test("A critical thermal state stops a background run with the cool-down wording", .timeLimit(.minutes(1)))
    func thermalStop() async throws {
        let rig = try makeCoordinatorRig(conditions: conditions(thermal: .critical))
        let source = try longAudio(in: rig.root)
        let run = Task { await rig.coordinator.transcribeImportedFile(at: source) }
        try await pollUntil { !rig.processing.submitted.isEmpty }
        rig.processing.start(FakeHandle(identifier: try #require(rig.processing.submitted.first).id))

        rig.controller.thermalStateChanged()
        let result = await run.value

        guard case .landed = result else { Issue.record("expected a landed run, got \(result)"); return }
        #expect(rig.notifier.posted.first?.body.contains("cool down") == true)
    }
}
