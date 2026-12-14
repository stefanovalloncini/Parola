import Foundation
import Observation
import ParolaCore

/// Whether programs on the bridge may record audio or use files. The answer lives in memory and goes when Parola quits.
@MainActor
@Observable
final class AutomationConsent {
    enum State: String, Sendable {
        case askFirst
        case allowed
        case denied
    }

    enum Reason: Equatable, Sendable, LogSafe {
        case audio
        case captions
        case file(String)
        /// The host an AI service would send audio or transcripts to.
        case service(String)
        /// Asked before any request, by a program that waits for the answer first.
        case ahead

        var logToken: String {
            switch self {
            case .audio: "audio"
            case .captions: "captions"
            case .file: "file"
            case .service: "service"
            case .ahead: "ahead"
            }
        }
    }

    /// How a wait for the answer ended.
    enum WaitResult: String, Sendable {
        case allowed
        case denied
        case timedOut
    }

    enum Answer: Sendable {
        case allow
        case deny
    }

    typealias Dismiss = @MainActor () -> Void

    /// Puts the question up and reports the answer once, whenever it comes. The closure it returns closes the question without one.
    typealias Asker = @MainActor (Reason, @escaping @MainActor (Answer) -> Void) -> Dismiss

    static let answerLimit: Duration = .seconds(25)
    static let longestWait: Duration = .seconds(600)

    static let refusal = AutomationError.permission(
        "The user didn't allow automation to record or use files. Ask Again in Settings → MCP & Automation lets Parola ask them again."
    )
    static let unanswered = AutomationError.timeout(
        "Parola is asking the user to allow automation to record or use files, and the question is still up. Call waitForAutomationConsent to wait for the answer, then send this request again."
    )

    private enum Outcome {
        case allowed
        case denied
        case unanswered
    }

    private struct Waiter {
        let continuation: CheckedContinuation<Outcome, Never>
        let timer: Task<Void, Never>
    }

    /// False in a test-mode launch that wasn't asked to ask, where nothing is gated.
    let isEnforced: Bool
    private(set) var state: State = .askFirst
    private(set) var asking = false

    @ObservationIgnored var asker: Asker = { _, answer in
        answer(.deny)
        return {}
    }
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var dismissQuestion: Dismiss?
    @ObservationIgnored private var waiters: [UUID: Waiter] = [:]

    init(isEnforced: Bool, clock: any Clock<Duration>) {
        self.isEnforced = isEnforced
        self.clock = clock
    }

    func authorise(_ reason: Reason, for command: AutomationCommand) async throws {
        if state == .askFirst, !asking {
            ParolaLog.notice(.appBridge, "bridge asks the user to allow \(reason) for \(command)")
            ask(reason)
        }
        switch state {
        case .allowed:
            return
        case .denied:
            ParolaLog.info(.appBridge, "bridge refused \(command): the user hasn't allowed \(reason)")
            throw Self.refusal
        case .askFirst:
            switch await nextAnswer() {
            case .allowed:
                return
            case .denied:
                throw Self.refusal
            case .unanswered:
                ParolaLog.notice(.appBridge, "bridge request \(command) timed out waiting for the user to allow \(reason)")
                throw Self.unanswered
            }
        }
    }

    /// Puts up the question a request to record or use a file would, unless one is up or it was answered, and waits up to `limit` for the answer. The question stays up after the limit.
    func waitForAnswer(within limit: Duration) async -> WaitResult {
        guard isEnforced else { return .allowed }
        if state == .askFirst, !asking {
            ParolaLog.notice(.appBridge, "bridge asks the user to allow automation before a request")
            ask(.ahead)
        }
        switch state {
        case .allowed:
            return .allowed
        case .denied:
            return .denied
        case .askFirst:
            switch await nextAnswer(within: limit) {
            case .allowed: return .allowed
            case .denied: return .denied
            case .unanswered: return .timedOut
            }
        }
    }

    /// Answers the open question the way a click does; false when none is up.
    @discardableResult
    func answerOpenQuestion(_ answer: Answer) -> Bool {
        guard asking else { return false }
        settle(answer)
        return true
    }

    /// Back to asking: Revoke and Ask Again in the pane, and a stopped bridge. A question still up closes and its waiting requests are refused.
    func reset() {
        let wasAsking = asking
        let dismiss = dismissQuestion
        asking = false
        dismissQuestion = nil
        state = .askFirst
        dismiss?()
        if wasAsking { release(.denied) }
    }

    private func ask(_ reason: Reason) {
        asking = true
        let dismiss = asker(reason) { [weak self] answer in self?.settle(answer) }
        if asking { dismissQuestion = dismiss }
    }

    private func settle(_ answer: Answer) {
        guard asking else { return }
        asking = false
        let dismiss = dismissQuestion
        dismissQuestion = nil
        switch answer {
        case .allow:
            state = .allowed
            ParolaLog.notice(.appBridge, "bridge consent allowed until quit")
            release(.allowed)
        case .deny:
            state = .denied
            ParolaLog.notice(.appBridge, "bridge consent not allowed")
            release(.denied)
        }
        dismiss?()
    }

    /// A wait whose client went away stops at once, as if its time had run out.
    private func nextAnswer(within limit: Duration = answerLimit) async -> Outcome {
        let id = UUID()
        let clock = clock
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let timer = Task { [weak self] in
                    try? await Task.sleep(for: limit, clock: clock)
                    guard !Task.isCancelled else { return }
                    self?.expire(id)
                }
                waiters[id] = Waiter(continuation: continuation, timer: timer)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.expire(id) }
        }
    }

    private func expire(_ id: UUID) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.timer.cancel()
        waiter.continuation.resume(returning: .unanswered)
    }

    private func release(_ outcome: Outcome) {
        let pending = waiters
        waiters = [:]
        for waiter in pending.values {
            waiter.timer.cancel()
            waiter.continuation.resume(returning: outcome)
        }
    }
}

extension AutomationConsent.Reason {
    /// The file a string argument names, for a command that reads or writes there.
    static func file(named name: String, in args: AutomationArgs) -> Self? {
        (try? args.optionalString(name)).map { .file($0) }
    }

    /// The first path of an array argument.
    static func firstFile(of name: String, in args: AutomationArgs) -> Self? {
        (try? args.stringArray(name))?.first.map { .file($0) }
    }
}

extension AutomationCommand: LogSafe {
    var logToken: String { name }
}
