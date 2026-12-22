import Foundation

enum DictationShared {
    static let appGroup = "group.app.parola.shared"
    static let url = URL(string: "parola://dictate")!
    static let controlKind = "app.parola.DictateControl"
    static let textLifetime: TimeInterval = 120
    static let requestLifetime: TimeInterval = 30
    static let heartbeatLifetime: TimeInterval = 15
}

/// Written only by the keyboard.
struct DictationRequest: Codable, Equatable, DictationSequenced {
    var seq = 0
    var id: String?
    var document: String?
    var at: Date?
    var delivered: String?
    var stopFor: String?
    var endSession: String?
}

/// Written only by the app.
struct DictationState: Codable, Equatable, DictationSequenced {
    enum Phase: String, Codable {
        case off, starting, ready, listening, working
    }

    var seq = 0
    var phase = Phase.off
    var aliveAt: Date?
    var utterance: String?
    var text: String?
    var textFor: String?
    var textAt: Date?
    var failure: String?
    var failureFor: String?
    var failureAt: Date?
    var session: String?
    var endsAt: Date?
    /// The utterance the app couldn't record from the background; the keyboard opens the app for it instead.
    var reopenFor: String?
}

protocol DictationSequenced {
    var seq: Int { get set }
}

enum DictationDelivery: Equatable {
    case nothing
    case insert(String)
    case pending(String)
    case failure(String)
    case reopen
}

enum DictationHandshake {
    static func isAlive(_ state: DictationState, now: Date) -> Bool {
        guard state.phase != .off, let alive = state.aliveAt else { return false }
        return now.timeIntervalSince(alive) <= DictationShared.heartbeatLifetime
    }

    /// The app is up and waiting between dictations: what the keyboard shows a countdown for.
    static func isWaiting(_ state: DictationState, now: Date) -> Bool {
        state.phase == .ready && isAlive(state, now: now)
    }

    static func open(_ state: inout DictationState, session: String) {
        state.phase = .starting
        state.session = session
        state.endsAt = nil
    }

    static func idle(_ state: inout DictationState, until: Date) {
        guard state.phase == .ready else { return }
        state.endsAt = until
    }

    static func endRequested(_ request: DictationRequest, session: String?) -> Bool {
        guard let session else { return false }
        return request.endSession == session
    }

    static func request(_ request: inout DictationRequest, id: String, document: String?, now: Date) {
        request.id = id
        request.document = document
        request.at = now
    }

    static func cancel(_ request: inout DictationRequest) {
        request.id = nil
        request.stopFor = nil
        request.document = nil
        request.at = nil
    }

    static func isFresh(_ request: DictationRequest, now: Date) -> Bool {
        guard request.id != nil, let at = request.at else { return false }
        return now.timeIntervalSince(at) <= DictationShared.requestLifetime
    }

    /// The utterance id the app should record now: a fresh request nobody has answered.
    static func begin(_ state: inout DictationState, request: DictationRequest, now: Date) -> String? {
        guard state.phase == .ready, let id = request.id, isFresh(request, now: now),
              request.delivered != id, state.textFor != id, state.failureFor != id,
              state.reopenFor != id else { return nil }
        state.phase = .listening
        state.utterance = id
        state.endsAt = nil
        return id
    }

    static func stopRequested(_ request: DictationRequest, utterance: String?) -> Bool {
        guard let utterance else { return false }
        return request.stopFor == utterance
    }

    static func working(_ state: inout DictationState) {
        guard state.phase == .listening else { return }
        state.phase = .working
    }

    /// Drops the text when the keyboard has asked for another utterance since.
    static func finish(_ state: inout DictationState, id: String, text: String, current: String?, now: Date) {
        close(&state, utterance: id)
        guard current == id else { return }
        state.text = text
        state.textFor = id
        state.textAt = now
        state.failure = nil
        state.failureFor = nil
        state.failureAt = nil
    }

    static func fail(_ state: inout DictationState, id: String, message: String, current: String?, now: Date) {
        close(&state, utterance: id)
        guard current == id else { return }
        state.failure = message
        state.failureFor = id
        state.failureAt = now
        state.text = nil
        state.textFor = nil
        state.textAt = nil
    }

    static func needsApp(_ state: inout DictationState, id: String) {
        close(&state, utterance: id)
        state.reopenFor = id
    }

    /// An ended session's utterance can answer while a newer one runs, and leaves that one alone.
    private static func close(_ state: inout DictationState, utterance id: String) {
        guard state.utterance == id else { return }
        if state.phase != .off { state.phase = .ready }
        state.utterance = nil
    }

    static func end(_ state: inout DictationState) {
        state.phase = .off
        state.aliveAt = nil
        state.utterance = nil
        state.session = nil
        state.endsAt = nil
    }

    /// What the keyboard does with the answer to its current request. A text for another field waits as `.pending`.
    static func delivery(request: DictationRequest, state: DictationState, document: String?, now: Date) -> DictationDelivery {
        guard let id = request.id, request.delivered != id else { return .nothing }
        if state.reopenFor == id { return .reopen }
        if state.failureFor == id, let failure = state.failure, let at = state.failureAt,
           now.timeIntervalSince(at) <= DictationShared.textLifetime { return .failure(failure) }
        guard state.textFor == id, let text = state.text, let at = state.textAt,
              now.timeIntervalSince(at) <= DictationShared.textLifetime else { return .nothing }
        return request.document == document ? .insert(text) : .pending(text)
    }

    static func markDelivered(_ request: inout DictationRequest) {
        request.delivered = request.id
        cancel(&request)
    }
}

/// One JSON file with a sequence number: a write that isn't newer than what is on disk is dropped.
struct DictationFile<Value: Codable & DictationSequenced & Equatable>: Sendable {
    let url: URL

    func read() -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    @discardableResult
    func write(_ value: Value) -> Bool {
        if let onDisk = read(), onDisk.seq >= value.seq { return false }
        guard let data = try? JSONEncoder().encode(value) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}

struct DictationStore: Sendable {
    private let requestFile: DictationFile<DictationRequest>
    private let stateFile: DictationFile<DictationState>

    init(directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        requestFile = DictationFile(url: directory.appendingPathComponent("dictation-request.json"))
        stateFile = DictationFile(url: directory.appendingPathComponent("dictation-state.json"))
    }

    init() {
        let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: DictationShared.appGroup)
            ?? FileManager.default.temporaryDirectory
        self.init(directory: container.appendingPathComponent("Dictation", isDirectory: true))
    }

    func readRequest() -> DictationRequest { requestFile.read() ?? DictationRequest() }
    func readState() -> DictationState { stateFile.read() ?? DictationState() }

    @discardableResult
    func updateRequest<Result>(_ change: (inout DictationRequest) -> Result) -> Result {
        let current = requestFile.read()
        var next = current ?? DictationRequest()
        next.seq = (current?.seq ?? 0) + 1
        let result = change(&next)
        requestFile.write(next)
        return result
    }

    @discardableResult
    func updateState<Result>(now: Date = Date(), _ change: (inout DictationState) -> Result) -> Result {
        let current = stateFile.read()
        var next = current ?? DictationState()
        next.seq = (current?.seq ?? 0) + 1
        let result = change(&next)
        if next.phase != .off { next.aliveAt = now }
        stateFile.write(next)
        return result
    }

    func isRunning(now: Date = Date()) -> Bool {
        DictationHandshake.isAlive(readState(), now: now)
    }
}

enum DictationSignal: String, CaseIterable, Sendable {
    case start, stop, end, changed

    var name: String { "app.parola.dictation.\(rawValue)" }

    func post() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true
        )
    }
}

final class DictationSignalListener: Sendable {
    private let handler: @Sendable (DictationSignal) -> Void

    init(handler: @escaping @Sendable (DictationSignal) -> Void) {
        self.handler = handler
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let me = Unmanaged.passUnretained(self).toOpaque()
        for signal in DictationSignal.allCases {
            CFNotificationCenterAddObserver(center, me, dictationSignalCallback, signal.name as CFString, nil, .deliverImmediately)
        }
    }

    deinit {
        CFNotificationCenterRemoveEveryObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque()
        )
    }

    fileprivate func receive(_ name: String) {
        guard let signal = DictationSignal.allCases.first(where: { $0.name == name }) else { return }
        handler(signal)
    }
}

private let dictationSignalCallback: CFNotificationCallback = { _, observer, name, _, _ in
    guard let observer, let name else { return }
    Unmanaged<DictationSignalListener>.fromOpaque(observer).takeUnretainedValue().receive(name.rawValue as String)
}
