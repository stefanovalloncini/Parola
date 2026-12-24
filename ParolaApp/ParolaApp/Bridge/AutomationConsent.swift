import Foundation
import Observation
import ParolaCore

/// Whether programs on the bridge may record audio or use files, in `outside`, whether they may open an unfamiliar address or send to a new place, in `deletions`, whether they may delete for good and, in `links`, whether a link may start a recording. The answers live in memory and go when Parola quits.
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
        /// A link whose address can carry more than the page it names.
        case address(String)
        case deletion(Deletion)
        /// Asked before any request, by a program that waits for the answer first.
        case ahead
        case link(LinkAction)

        var logToken: String {
            switch self {
            case .audio: "audio"
            case .captions: "captions"
            case .file: "file"
            case .service: "service"
            case .address: "address"
            case .deletion: "deletion"
            case .ahead: "ahead"
            case .link(let action): "\(action.rawValue)Link"
            }
        }
    }

    /// What a program would delete with no way back.
    enum Deletion: Equatable, Sendable {
        case recording(title: String)
        case audio(title: String)
        /// A setting that empties or shortens the dictation history.
        case dictations
    }

    /// What a `parola://` link that listens asks for.
    enum LinkAction: String, Sendable {
        case record
        case meeting
        case dictate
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
    static let outsideRefusal = AutomationError.permission(
        "The user didn't allow automation to open unfamiliar links or send to new places. Ask Again in Settings → MCP & Automation lets Parola ask them again."
    )
    static let deletionRefusal = AutomationError.permission(
        "The user didn't allow automation to delete anything for good. Ask Again in Settings → MCP & Automation lets Parola ask them again."
    )
    static let unanswered = AutomationError.timeout(
        "Parola is asking the user to allow automation to record or use files, and the question is still up. Call waitForAutomationConsent to wait for the answer, then send this request again."
    )
    static let outsideUnanswered = AutomationError.timeout(
        "Parola is asking the user to allow automation to open an unfamiliar link or send to a new place, and the question is still up. Call waitForAutomationConsent to wait for the answer, then send this request again."
    )
    static let deletionUnanswered = AutomationError.timeout(
        "Parola is asking the user to allow automation to delete something for good, and the question is still up. Call waitForAutomationConsent to wait for the answer, then send this request again."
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
    /// The word only the desktop widgets' links carry.
    @ObservationIgnored var widgetLinkKey: @MainActor () -> String? = { DesktopWidgetStore.linkKey(in: DesktopWidgetStore.containerURL) }
    /// The same question for links, with an answer of its own: allowing a link opens nothing to programs on the bridge.
    @ObservationIgnored private(set) lazy var links = makeSeparate()
    /// The same question for what would leave this Mac, with an answer of its own: a program allowed to record or use files can still send nothing to a place nobody has seen.
    @ObservationIgnored private(set) lazy var outside = makeSeparate()
    /// And for deleting for good: allowing a program to record or use files lets none delete.
    @ObservationIgnored private(set) lazy var deletions = makeSeparate()
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var dismissQuestion: Dismiss?
    @ObservationIgnored private var startOnAllow: (@MainActor () -> Void)?
    @ObservationIgnored private var waiters: [UUID: Waiter] = [:]

    init(isEnforced: Bool, clock: any Clock<Duration>) {
        self.isEnforced = isEnforced
        self.clock = clock
    }

    private func makeSeparate() -> AutomationConsent {
        let separate = AutomationConsent(isEnforced: isEnforced, clock: clock)
        separate.asker = { [weak self] reason, answer in
            guard let self else {
                answer(.deny)
                return {}
            }
            return self.asker(reason, answer)
        }
        return separate
    }

    /// The question a program can wait on: the one that is up, else the one about recording and files.
    var awaited: AutomationConsent {
        asking ? self : [outside, deletions].first(where: \.asking) ?? self
    }

    /// Asks where the reason belongs: `outside` for an address or a service, `deletions` for a deletion, here for the rest.
    func authorise(_ reason: Reason, for command: AutomationCommand) async throws {
        switch reason {
        case .service, .address:
            try await outside.obtain(reason, for: command, refusal: Self.outsideRefusal, unanswered: Self.outsideUnanswered)
        case .deletion:
            try await deletions.obtain(reason, for: command, refusal: Self.deletionRefusal, unanswered: Self.deletionUnanswered)
        default: try await obtain(reason, for: command, refusal: Self.refusal, unanswered: Self.unanswered)
        }
    }

    private func obtain(
        _ reason: Reason, for command: AutomationCommand, refusal: AutomationError, unanswered: AutomationError
    ) async throws {
        if state == .askFirst, !asking {
            ParolaLog.notice(.appBridge, "bridge asks the user to allow \(reason) for \(command)")
            ask(reason)
        }
        switch state {
        case .allowed:
            return
        case .denied:
            ParolaLog.info(.appBridge, "bridge refused \(command): the user hasn't allowed \(reason)")
            throw refusal
        case .askFirst:
            switch await nextAnswer() {
            case .allowed:
                return
            case .denied:
                throw refusal
            case .unanswered:
                ParolaLog.notice(.appBridge, "bridge request \(command) timed out waiting for the user to allow \(reason)")
                throw unanswered
            }
        }
    }

    /// Runs `start` at once when links are allowed or the link is a widget's own, else once the question this link raises is answered with Allow. A link that comes while the question is up, or after Don't Allow, starts nothing.
    func authorise(_ action: LinkAction, at url: URL, start: @escaping @MainActor () -> Void) {
        guard isEnforced, state != .allowed, !isFromWidget(url) else { return start() }
        let reason = Reason.link(action)
        guard state == .askFirst, !asking else {
            ParolaLog.notice(.appBridge, "nothing started for \(reason): the user hasn't allowed links")
            return
        }
        ParolaLog.notice(.appBridge, "Parola asks the user to allow \(reason)")
        // The question takes the focus from the field dictation would type into, so a dictate link only asks.
        if action != .dictate { startOnAllow = start }
        ask(reason)
    }

    private func isFromWidget(_ url: URL) -> Bool {
        guard let key = DesktopWidgetLink.key(in: url) else { return false }
        return key == widgetLinkKey()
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
        startOnAllow = nil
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
        let start = startOnAllow
        dismissQuestion = nil
        startOnAllow = nil
        switch answer {
        case .allow:
            state = .allowed
            ParolaLog.notice(.appBridge, "consent allowed until quit")
            release(.allowed)
        case .deny:
            state = .denied
            ParolaLog.notice(.appBridge, "consent not allowed")
            release(.denied)
        }
        dismiss?()
        if answer == .allow { start?() }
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

    /// The link in `url`, unless it is a plain page on a site people take links from.
    @MainActor
    static func unfamiliarLink(in args: AutomationArgs, model: AppModel) -> Self? {
        guard model.features.isEnabled(.youtube), let text = try? args.string("url"),
              let url = URL(string: text), url.isWebLink, !url.isPlainSitePage else { return nil }
        return .address(url.absoluteString)
    }

    /// The first path of an array argument.
    static func firstFile(of name: String, in args: AutomationArgs) -> Self? {
        (try? args.stringArray(name))?.first.map { .file($0) }
    }
}

extension AutomationCommand: LogSafe {
    var logToken: String { name }
}
