import AppKit
import Foundation
import ParolaCore

/// What a test note did, for the destination editor.
enum TestNoteOutcome: Equatable {
    case written(URL?)
    case failed(String)
}

/// What the transcript column says about the last delivery.
struct DeliveryNotice: Equatable {
    enum State: Equatable {
        case sent(URL?)
        case queued(Date)
        case failed(String)
    }

    let entryID: LibraryEntry.ID
    let destinationID: UUID
    let destinationName: String
    let state: State
    /// How much personal data was hidden in what went out; nil when none was to be.
    var hidden: PersonalDataCount?

    /// A send that won't be tried again waits for the user; one that went out or will retry leaves on its own.
    var autoDismisses: Bool {
        if case .failed = state { return false }
        return true
    }
}

/// Which Send To editor to open: a blank one for a kind, or the one for a destination in the list.
struct DestinationEditorRequest: Equatable {
    enum Target: Equatable {
        case new(DestinationKind)
        case existing(UUID)
    }

    let target: Target
    let token = UUID()
}

/// What sending a transcript to a destination reads and calls on the rest of the app, each an existing member of `AppModel`.
@MainActor
protocol DeliveryHost: PersonalDataSource {
    // MARK: - Library
    var selectedEntryID: LibraryEntry.ID? { get }
    // MARK: - Open entry
    @discardableResult
    func flushPendingTranscriptSave() async -> Bool
    // MARK: - Toasts
    var sideWork: SideWork { get }
}

extension AppModel: DeliveryHost {}

/// Sends a transcript to the destinations the person set up, keeps the list and the queue behind it, and says how the last send went.
@MainActor
@Observable
final class DeliveryController {
    /// Written only through `setDestinations(_:)`.
    private(set) var destinations: [AnyDestination] = []
    var deliveryNotice: DeliveryNotice?
    /// Set by the test bridge to open a Send To editor without a click.
    var destinationEditorRequest: DestinationEditorRequest?
    @ObservationIgnored lazy var deliveryEngine: DeliveryEngine = makeDeliveryEngine()
    @ObservationIgnored lazy var deliveryEnvironment = DeliveryEnvironment(
        secrets: deliverySecrets,
        transport: { URLSessionTransport.shared(trust: $0) },
        clock: clock,
        notionHeadings: NotionHeadings(
            summary: String(localized: "Summary"),
            actionItems: String(localized: "Action Items"),
            chapters: String(localized: "Chapters"),
            notes: String(localized: "Notes"),
            transcript: String(localized: "Transcript")
        ),
        localApps: localApps
    )
    /// Add to Reminders…, for the open transcript's action items.
    @ObservationIgnored let reminders: TaskReminders
    @ObservationIgnored private(set) var volumeMountObservation: NotificationObservation?
    @ObservationIgnored private weak var host: (any DeliveryHost)?
    /// What the last hidden copy of each entry hid, for the notice of the send it was made for.
    @ObservationIgnored private var hiddenCounts: [LibraryEntry.ID: PersonalDataCount] = [:]

    private let library: LibraryStore
    private let clock: any Clock<Duration>
    private let features: FeatureSet
    private let defaults: UserDefaults
    private let deliverySecrets: any SecretStore
    private let localApps: any LocalAppLauncher

    init(
        library: LibraryStore, clock: any Clock<Duration>, features: FeatureSet, defaults: UserDefaults,
        deliverySecrets: any SecretStore, localApps: any LocalAppLauncher = UnavailableLocalApps(),
        reminders: TaskReminders = TaskReminders()
    ) {
        self.library = library
        self.clock = clock
        self.features = features
        self.defaults = defaults
        self.deliverySecrets = deliverySecrets
        self.localApps = localApps
        self.reminders = reminders
    }

    static func make(for bootstrap: AppBootstrap, library: LibraryStore, features: FeatureSet, defaults: UserDefaults) -> DeliveryController {
        DeliveryController(
            library: library, clock: bootstrap.clock, features: features, defaults: defaults,
            deliverySecrets: bootstrap.deliverySecrets
                ?? (bootstrap.mode == .test ? InMemorySecretStore() : KeychainSecretStore.shared),
            localApps: bootstrap.mode == .test ? UnavailableLocalApps() : SystemLocalApps(),
            reminders: TaskReminders.make(for: bootstrap)
        )
    }

    func connect(to host: any DeliveryHost) {
        precondition(self.host == nil, "delivery connects to its host once")
        self.host = host
    }

    var destinationsEnabled: Bool { features.isEnabled(.destinations) }

    var hasAutoSendDestination: Bool {
        destinationsEnabled && destinations.contains { $0.isEnabled && $0.autoSend }
    }

    /// Whether a send to `targets` would reach anything: nil asks the destinations that send on their own.
    func canAutoSend(to targets: Set<UUID>?) -> Bool {
        guard let targets else { return hasAutoSendDestination }
        return destinationsEnabled && destinations.contains { $0.isEnabled && targets.contains($0.id) }
    }

    var destinationNames: [UUID: String] {
        Dictionary(destinations.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    /// The destinations the Send to menus offer.
    var sendableDestinations: [AnyDestination] {
        guard destinationsEnabled else { return [] }
        return destinations.filter { $0.isEnabled && $0.destination != nil }
    }

    /// The notice the window shows: the one raised for the entry on screen, any notice while nothing is open (a send from a library row),
    /// and a send that didn't go out wherever the person is by then.
    var visibleDeliveryNotice: DeliveryNotice? {
        guard let host else { return nil }
        guard let notice = deliveryNotice else { return nil }
        guard let selected = host.selectedEntryID, notice.entryID != selected else { return notice }
        if case .sent = notice.state { return nil }
        return notice
    }

    // MARK: - The list

    func loadDestinations() {
        if let stored = defaults.storedJSON([AnyDestination].self, for: .destinations).loaded(ifAbsent: []) { setDestinations(stored) }
    }

    /// The one way the destination list changes: add, edit, remove and move all land here, and so
    /// does the bridge.
    func setDestinations(_ destinations: [AnyDestination]) {
        guard destinationsEnabled else { return }
        let bound = destinations.map { $0.bound(to: deliveryEnvironment) }
        let kept = Set(bound.flatMap(\.secretRefs))
        let orphaned = self.destinations.flatMap(\.secretRefs).filter { !kept.contains($0) }
        self.destinations = bound
        defaults.writeJSON(bound.filter(\.isPersistable), for: .destinations)
        if !orphaned.isEmpty {
            let secrets = deliveryEnvironment.secrets
            Task { await secrets.remove(orphaned) }
        }
    }

    func addDestination(_ destination: AnyDestination) {
        setDestinations(destinations + [destination])
    }

    /// An edit is often the fix for a folder that went missing, so what waited for it goes out now.
    func updateDestination(_ destination: AnyDestination) {
        guard let index = destinations.firstIndex(where: { $0.id == destination.id }) else {
            addDestination(destination)
            return
        }
        var updated = destinations
        updated[index] = destination
        setDestinations(updated)
        guard destinationsEnabled else { return }
        let engine = deliveryEngine
        Task { await engine.retryNow(destinationID: destination.id) }
    }

    func removeDestination(id: UUID) {
        setDestinations(destinations.filter { $0.id != id })
    }

    func moveDestination(id: UUID, by offset: Int) {
        guard let index = destinations.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard destinations.indices.contains(target) else { return }
        var updated = destinations
        updated.swapAt(index, target)
        setDestinations(updated)
    }

    func destination(id: UUID) -> AnyDestination? {
        destinations.first { $0.id == id }
    }

    // MARK: - The engine

    /// A `--library` override keeps its queue next to that library, so a test or the sandbox never
    /// writes into the real one under Application Support.
    var deliveryDirectory: URL {
        library.libraryURL == LibraryStore.defaultLibraryURL
            ? DeliveryQueueStore.defaultDirectory
            : library.libraryURL.appendingPathComponent("Delivery", isDirectory: true)
    }

    /// A vault on a drive that was just plugged in can take what queued for it without waiting out its backoff.
    func observeVolumeMounts(on center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        volumeMountObservation = NotificationObservation(
            center: center, name: NSWorkspace.didMountNotification
        ) { [weak self] in
            self?.retryDeliveriesAfterMount()
        }
    }

    private func retryDeliveriesAfterMount() {
        guard destinationsEnabled else { return }
        let engine = deliveryEngine
        Task { await engine.retryNow() }
    }

    private func makeDeliveryEngine() -> DeliveryEngine {
        let library = self.library
        return DeliveryEngine(
            destinations: { [weak self] in await self?.destinations ?? [] },
            payload: { entryID in
                try await DeliveryPayload.load(entryID, from: library)
            },
            store: DeliveryQueueStore(directory: deliveryDirectory),
            clock: clock,
            hiding: DeliveryHiding(
                isOn: { [weak self] in await self?.hidesPersonalData ?? true },
                copy: { [weak self] payload in
                    guard let self else { throw CancellationError() }
                    return try await self.hiddenCopy(of: payload)
                }
            ),
            recordReceipt: { receipt, entryID in
                do {
                    try await library.appendDelivery(receipt, for: entryID)
                } catch {
                    ParolaLog.error(.library, "delivery receipt could not be saved", [.error: .error(error)])
                }
            },
            retryEnded: { [weak self] attempt, entryID in await self?.showRetry(attempt, entryID: entryID) }
        )
    }

    // MARK: - Personal data

    /// Without a host there is nobody to ask, and what can't be hidden doesn't go.
    private var hidesPersonalData: Bool { host.map { PersonalDataHider($0).isOn } ?? true }

    private func hiddenCopy(of payload: DeliveryPayload) async throws -> DeliveryPayload {
        guard let host else { throw CancellationError() }
        let hidden = try await payload.hidingPersonalData(with: PersonalDataHider(host).readyFinder)
        hiddenCounts[payload.entryID] = hidden.count
        return hidden.payload
    }

    // MARK: - Sending

    /// Sends one after the other; the first that failed for good is what the toast ends on.
    func sendEntries(_ ids: [LibraryEntry.ID], to destinationID: UUID) async {
        guard let host, destinationsEnabled else { return }
        let job = host.sideWork.begin(sendingTitle(destinationID))
        defer { host.sideWork.end(job) }
        var failure: DeliveryNotice?
        for (index, id) in ids.enumerated() {
            if ids.count > 1 { host.sideWork.progress(job, Double(index) / Double(ids.count)) }
            _ = await send(id, to: destinationID)
            if failure == nil, case .failed = deliveryNotice?.state { failure = deliveryNotice }
        }
        if let failure { deliveryNotice = failure }
    }

    /// One entry's send, as the toast's Retry and the bridge ask for it.
    @discardableResult
    func sendEntry(_ entryID: LibraryEntry.ID, to destinationID: UUID) async -> DeliveryOutcome? {
        guard let host, destinationsEnabled else { return nil }
        let job = host.sideWork.begin(sendingTitle(destinationID))
        defer { host.sideWork.end(job) }
        return await send(entryID, to: destinationID)
    }

    private func sendingTitle(_ destinationID: UUID) -> String {
        String(localized: "Sending to \(destination(id: destinationID)?.name ?? "")…")
    }

    private func send(_ entryID: LibraryEntry.ID, to destinationID: UUID) async -> DeliveryOutcome? {
        guard let host else { return nil }
        let name = destination(id: destinationID)?.name ?? ""
        // What an earlier send came to would read as this one's.
        deliveryNotice = nil
        // The payload is read from the library, which is up to a second behind an edit.
        if entryID == host.selectedEntryID { await host.flushPendingTranscriptSave() }
        hiddenCounts[entryID] = nil
        let outcome = await deliveryEngine.send(entryID: entryID, to: destinationID)
        deliveryNotice = DeliveryNotice(
            entryID: entryID,
            destinationID: destinationID,
            destinationName: name,
            state: Self.noticeState(for: outcome),
            hidden: hiddenCounts[entryID]
        )
        return outcome
    }

    /// Fans a finished transcription out to the auto-send destinations. The completion hook is the
    /// only caller; a batch run never reaches it.
    func autoSendEntry(_ entryID: LibraryEntry.ID, to targets: Set<UUID>? = nil) async {
        guard destinationsEnabled else { return }
        hiddenCounts[entryID] = nil
        let collector = AttemptCollector()
        let attempts = await deliveryEngine.sendAutomatically(entryID: entryID, to: targets) { [weak self] attempt in
            let landed = await collector.add(attempt)
            await self?.showAutoSendNotice(landed, entryID: entryID)
        }
        showAutoSendNotice(attempts, entryID: entryID)
    }

    /// What a send that waited came to, minutes or days after it was asked for. A success never takes the place of a failure still to be read.
    private func showRetry(_ attempt: DeliveryAttempt, entryID: LibraryEntry.ID) {
        if attempt.outcome.isDelivered, case .failed = deliveryNotice?.state { return }
        deliveryNotice = DeliveryNotice(
            entryID: entryID, destinationID: attempt.destinationID, destinationName: attempt.destinationName,
            state: Self.noticeState(for: attempt.outcome), hidden: hiddenCounts[entryID]
        )
    }

    private func showAutoSendNotice(_ attempts: [DeliveryAttempt], entryID: LibraryEntry.ID) {
        guard var notice = Self.notice(for: attempts, entryID: entryID) else { return }
        notice.hidden = hiddenCounts[entryID]
        deliveryNotice = notice
    }

    /// One line for a fan-out: the first destination that did not deliver, or every destination
    /// that did.
    static func notice(for attempts: [DeliveryAttempt], entryID: LibraryEntry.ID) -> DeliveryNotice? {
        guard let first = attempts.first else { return nil }
        if let problem = attempts.first(where: { !$0.outcome.isDelivered }) {
            return DeliveryNotice(
                entryID: entryID,
                destinationID: problem.destinationID,
                destinationName: problem.destinationName,
                state: noticeState(for: problem.outcome)
            )
        }
        // Reveal can only point at one note, so it is offered when there is only one.
        let location = attempts.count == 1 ? first.outcome.receipt?.location : nil
        return DeliveryNotice(
            entryID: entryID,
            destinationID: first.destinationID,
            destinationName: attempts.map(\.destinationName).joined(separator: ", "),
            state: .sent(location)
        )
    }

    /// Retries what the toast is reporting. It goes through ``sendEntry(_:to:)`` so the attempt
    /// count keeps counting from the queue.
    func retryDelivery() async {
        guard let notice = deliveryNotice else { return }
        await sendEntry(notice.entryID, to: notice.destinationID)
    }

    func dismissDeliveryNotice() {
        deliveryNotice = nil
    }

    /// Writes one sample note so the editor can prove the folder and the template work. It never
    /// touches the library: nothing is recorded against an entry.
    func sendTestNote(to destination: ObsidianVaultFolderDestination) async -> TestNoteOutcome {
        guard destinationsEnabled else { return .failed(String(localized: "Send To is turned off.")) }
        do {
            let receipt = try await destination.deliver(Self.sampleDeliveryPayload())
            return .written(receipt.location)
        } catch {
            return .failed(FailureText.message(for: error))
        }
    }

    nonisolated static func sampleDeliveryPayload() -> DeliveryPayload {
        let segments = [
            TranscriptSegment(
                id: 0, start: 0, end: 4,
                text: String(localized: "This is a test note from Parola."),
                speaker: String(localized: "Speaker 1")
            ),
            TranscriptSegment(
                id: 1, start: 4, end: 9,
                text: String(localized: "If you can read it in your vault, the folder and the filename work."),
                speaker: String(localized: "Speaker 2")
            ),
        ]
        let transcript = Transcript(
            segments: segments,
            language: "en",
            modelName: "parola-sample",
            durationSeconds: 9
        )
        var spec = ExportSpec.standard(for: .md)
        spec.options.speakers = true
        let markdown = (try? Exporters.exporter(for: spec).renderText(transcript)) ?? ""
        return DeliveryPayload(
            entryID: "sample",
            title: String(localized: "Parola test note"),
            shortSummary: String(localized: "A sample Parola writes to check a destination."),
            createdAt: Date(),
            duration: 9,
            language: "en",
            modelName: "parola-sample",
            speakers: transcript.uniqueSpeakers,
            labels: [String(localized: "sample")],
            category: .transcription,
            transcript: transcript,
            favorites: [0],
            markdown: markdown
        )
    }

    // MARK: - Outcome to notice

    static func noticeState(for outcome: DeliveryOutcome) -> DeliveryNotice.State {
        switch outcome {
        case .delivered(let receipt): return .sent(receipt.location)
        case .queued(_, let nextAt): return .queued(nextAt)
        case .skipped(let reason): return .failed(FailureText.message(for: reason))
        }
    }
}

/// The outcomes of an automatic send as they land, one destination at a time.
private actor AttemptCollector {
    private var attempts: [DeliveryAttempt] = []

    func add(_ attempt: DeliveryAttempt) -> [DeliveryAttempt] {
        attempts.append(attempt)
        return attempts
    }
}

/// A notification observer that goes away with its owner.
final class NotificationObservation {
    private let center: NotificationCenter
    private let token: any NSObjectProtocol

    init(center: NotificationCenter, name: Notification.Name, handler: @escaping @MainActor () -> Void) {
        self.center = center
        token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }

    deinit {
        center.removeObserver(token)
    }
}
