import Foundation

/// The running app as a client that drives it one command at a time sees it: JSON objects in and out, the commands it
/// serves, and the question it asks before a command uses a file. `parola app` runs on it.
public struct AppBridge: Sendable {
    public static let consentCommand = "waitForAutomationConsent"
    /// The longest the app lets `waitForAutomationConsent` wait.
    public static let longestConsentWait: Duration = .seconds(600)

    public enum ConsentAnswer: String, Sendable {
        case allowed
        case denied
        case timedOut
    }

    /// The question about automation was answered Don't Allow, or nobody answered it in time; nothing was queued.
    public struct ConsentNotGiven: LocalizedError, Equatable {
        public let answer: ConsentAnswer

        public var errorDescription: String? {
            switch answer {
            case .denied:
                "The user didn't allow automation to record or use files. Ask Again in Settings → MCP & Automation lets Parola ask them again."
            case .allowed, .timedOut:
                "Nobody answered Parola's question about automation using files in time. It is still up in Parola: answer it, then try again."
            }
        }
    }

    /// What `_handshake` reports: the commands this launch serves, and a one-line summary for those it can name.
    public struct Handshake: Sendable, Equatable {
        public let commands: [String]
        public let appVersion: String?
        let reportedSummaries: [String: String]

        public func serves(_ command: String) -> Bool { commands.contains(command) }

        /// `startBatch` and `addBatchFiles` learned per-file choices together with the consent wait, and an app that
        /// doesn't know an argument ignores it, so the command list is the only way to tell.
        public var takesBatchChoices: Bool { serves(AppBridge.consentCommand) }

        /// The app's own summary when it reports one, else the first sentence of the MCP tool that forwards to it.
        public func summary(of command: String) -> String? {
            if let reported = reportedSummaries[command], !reported.isEmpty { return reported }
            guard let description = TypedToolRegistry.byCommand[command]?.description else { return nil }
            guard let end = description.range(of: ". ") else { return description }
            return String(description[..<end.lowerBound]) + "."
        }
    }

    /// Choices `startBatch` applies to the files of one call, leaving the app's settings alone.
    public struct BatchChoices: Sendable, Equatable {
        public var language: String?
        public var model: String?
        public var exportFormats: [String]?
        public var exportDir: String?

        public init(language: String? = nil, model: String? = nil, exportFormats: [String]? = nil, exportDir: String? = nil) {
            self.language = language
            self.model = model
            self.exportFormats = exportFormats
            self.exportDir = exportDir
        }

        public var isEmpty: Bool { self == BatchChoices() }

        var arguments: [String: Any] {
            var out: [String: Any] = [:]
            if let language { out["language"] = language }
            if let model { out["model"] = model }
            if let exportFormats { out["exportFormats"] = exportFormats }
            if let exportDir { out["exportDir"] = exportDir }
            return out
        }
    }

    public static let choicesDroppedNote = "This Parola takes no language, model or export choice per file, so these files follow its settings."
    public static let askingAgainNote = "This Parola can't wait for the answer to its question, so the files are sent again until it is answered."

    private let bridge: any BridgeProtocol
    public static let questionUpNote = "Parola is asking whether to allow this. Answer it in Parola's window."

    private let retryPause: Duration
    private let questionNoteDelay: Duration

    public init(bridge: any BridgeProtocol = BridgeClient()) {
        self.init(bridge: bridge, retryPause: .seconds(1))
    }

    init(bridge: any BridgeProtocol, retryPause: Duration, questionNoteDelay: Duration = .seconds(2)) {
        self.bridge = bridge
        self.retryPause = retryPause
        self.questionNoteDelay = questionNoteDelay
    }

    /// The reply as the bridge client prints it: pretty, sorted JSON, a bare value wrapped as `{"value": …}`.
    public func callText(_ command: String, argsJSON: Data) async throws -> String {
        try await bridge.call(command, argsJSON: argsJSON)
    }

    /// The reply parsed: an object, an array, or a bare value wrapped as `{"value": …}`.
    public func call(_ command: String, _ args: [String: Any] = [:]) async throws -> Any {
        let data = try JSONSerialization.data(withJSONObject: args)
        let text = try await bridge.call(command, argsJSON: data)
        return try JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
    }

    public func handshake() async throws -> Handshake {
        let reply = try await call("_handshake") as? [String: Any] ?? [:]
        return Handshake(
            commands: (reply["commands"] as? [String] ?? []).sorted(),
            appVersion: reply["appVersion"] as? String,
            reportedSummaries: reply["summaries"] as? [String: String] ?? [:]
        )
    }

    /// Puts up the question, or joins the one already up, and waits for the answer; nil when the app has no such command.
    public func waitForConsent(within wait: Duration) async throws -> ConsentAnswer? {
        let reply: Any
        do {
            reply = try await call(Self.consentCommand, ["timeoutMs": Self.milliseconds(min(wait, Self.longestConsentWait))])
        } catch let failure as BridgeClient.BridgeFailure where failure.code == "UNKNOWN_COMMAND" {
            return nil
        }
        guard let raw = (reply as? [String: Any])?["answer"] as? String, let answer = ConsentAnswer(rawValue: raw) else {
            throw BridgeClient.BridgeFailure(message: "Parola answered \(Self.consentCommand) with something this parola can't read.")
        }
        return answer
    }

    /// Queues `paths` with `choices`. With `consentWait`, the answer to the app's question comes first: from the consent
    /// command when the app has it, otherwise by sending the files again each time the app's own wait runs out.
    /// `note` gets one line for each fallback taken.
    public func startBatch(
        paths: [String],
        choices: BatchChoices = BatchChoices(),
        consentWait: Duration? = nil,
        note: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> Any {
        var args: [String: Any] = ["paths": paths]
        if !choices.isEmpty {
            if try await handshake().takesBatchChoices {
                args.merge(choices.arguments) { _, chosen in chosen }
            } else {
                note(Self.choicesDroppedNote)
            }
        }
        guard let consentWait else { return try await call("startBatch", args) }
        if let answer = try await sayingTheQuestionIsUp(note, { try await waitForConsent(within: consentWait) }) {
            guard answer == .allowed else { throw ConsentNotGiven(answer: answer) }
            return try await call("startBatch", args)
        }
        return try await sendingAgainWhileAsked("startBatch", args, for: consentWait, note: note)
    }

    private func sayingTheQuestionIsUp<Answer>(
        _ note: @escaping @Sendable (String) -> Void, _ wait: () async throws -> Answer
    ) async throws -> Answer {
        let delay = questionNoteDelay
        let reminder = Task {
            try await Task.sleep(for: delay, clock: ContinuousClock())
            note(Self.questionUpNote)
        }
        defer { reminder.cancel() }
        return try await wait()
    }

    private func sendingAgainWhileAsked(
        _ command: String, _ args: [String: Any], for wait: Duration, note: @Sendable (String) -> Void
    ) async throws -> Any {
        let deadline = ContinuousClock.now + wait
        var noted = false
        while true {
            do {
                return try await call(command, args)
            } catch let failure as BridgeClient.BridgeFailure where failure.code == "TIMEOUT" {
                guard ContinuousClock.now < deadline else { throw ConsentNotGiven(answer: .timedOut) }
                if !noted {
                    note(Self.askingAgainNote)
                    noted = true
                }
                try await Task.sleep(for: retryPause, clock: ContinuousClock())
            }
        }
    }

    static func milliseconds(_ duration: Duration) -> Int {
        let parts = duration.components
        return max(1, Int(parts.seconds) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000))
    }
}
