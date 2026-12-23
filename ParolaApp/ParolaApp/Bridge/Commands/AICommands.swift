import Foundation
import ParolaCore

extension ParolaAutomationServer {
    func aiCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "setAIServices",
                area: .settings,
                summary: "Replaces the configured AI services with an array of {id, kind, name, endpoint, model} rows. In test mode a row may carry an apiKey, which goes to the in-memory key store. Replies {aiServices} without any key.",
                kind: .mutating,
                args: [
                    .init(name: "services", kind: .any, required: true, summary: "Array of AI service rows"),
                ],
                asksFirst: { args, model in Self.reachingServiceHost(in: args, model: model).map { .service($0) } },
                handler: { args, ctx in
                    try ctx.require(.ai)
                    guard case .array(let raw)? = args.rawValue("services") else {
                        throw AutomationError.invalidArgs(field: "services", reason: "must be an array of services")
                    }
                    guard let decoded = Self.decodeServices(raw) else {
                        throw AutomationError.invalidArgs(field: "services", reason: "could not decode the given services")
                    }
                    if ctx.model.mode != .test, raw.contains(where: { Self.carriesAPIKey($0) }) {
                        throw AutomationError.invalidArgs(field: "services", reason: "apiKey is test-mode only")
                    }
                    if let broken = decoded.first(where: { $0.kind == .custom && $0.endpoint == nil }) {
                        throw AutomationError.invalidArgs(
                            field: "services",
                            reason: "a custom service needs an endpoint (\(broken.name))"
                        )
                    }
                    if !ctx.model.remoteAIAcknowledged, decoded.contains(where: { $0.choice.isRemote }) {
                        throw Self.noticeRequired
                    }
                    ctx.model.setAIServices(decoded)
                    await Self.storeTestKeys(from: raw, services: decoded, model: ctx.model)
                    return .object(["aiServices": ParolaAutomationServer.aiServicesState(ctx.model)])
                }
            ),

            AutomationCommand(
                name: "setLanguageModelSelection",
                area: .settings,
                summary: "Replaces the per-task model selection. Takes {choices: {summary|cardMetadata|chat|prompts|dictationCleanup: {kind, …}}}; an unknown kind reads as on device. Replies {languageModelSelection}.",
                kind: .mutating,
                args: [
                    .init(name: "selection", kind: .object, required: true, summary: "LanguageModelSelection JSON"),
                ],
                handler: { args, ctx in
                    try ctx.require(.ai)
                    guard let raw = args.rawValue("selection") else {
                        throw AutomationError.invalidArgs(field: "selection", reason: "must be a selection object")
                    }
                    guard let data = try? JSONSerialization.data(withJSONObject: raw.jsonObject),
                          let decoded = try? JSONDecoder().decode(LanguageModelSelection.self, from: data) else {
                        throw AutomationError.invalidArgs(field: "selection", reason: "could not decode the given selection")
                    }
                    if !ctx.model.remoteAIAcknowledged, LanguageModelTask.allCases.contains(where: { decoded[$0].isRemote }) {
                        throw Self.noticeRequired
                    }
                    ctx.model.setLanguageModelSelection(decoded)
                    return .object([
                        "languageModelSelection": ParolaAutomationServer.encode(ctx.model.languageModelSelection),
                    ])
                }
            ),

            AutomationCommand(
                name: "testAIService",
                area: .settings,
                summary: "Asks one configured service a one-line question. Replies {ok, message, ms}: message is the reply, or the error when ok is false.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Service id from getState.aiServices"),
                ],
                handler: { args, ctx in
                    try ctx.require(.ai)
                    let raw = try args.string("id")
                    guard let id = UUID(uuidString: raw) else {
                        throw AutomationError.invalidArgs(field: "id", reason: "must be a UUID")
                    }
                    guard let result = await ctx.model.testAIService(id: id) else {
                        throw AutomationError.notFound(kind: "aiService", id: raw)
                    }
                    return .object([
                        "ok": .bool(result.ok),
                        "message": .string(result.message),
                        "ms": .int(result.milliseconds),
                    ])
                }
            ),
        ]
    }

    private static func decodeServices(_ raw: [AutomationValue]) -> [AIServiceConfig]? {
        guard let data = try? JSONSerialization.data(withJSONObject: raw.map { $0.jsonObject }) else { return nil }
        return try? JSONDecoder().decode([AIServiceConfig].self, from: data)
    }

    /// Where audio or text would go that did not go there before: a remote service added, or one that exists given another kind, endpoint or transcription model.
    private static func reachingServiceHost(in args: AutomationArgs, model: AppModel) -> String? {
        guard case .array(let raw)? = args.rawValue("services"), let rows = decodeServices(raw) else { return nil }
        let current = Dictionary(model.aiServices.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return rows.first { row in
            guard row.choice.isRemote else { return false }
            guard let before = current[row.id] else { return true }
            return !before.choice.isRemote
                || before.kind != row.kind
                || before.endpoint != row.endpoint
                || (before.transcriptionModel ?? "") != (row.transcriptionModel ?? "")
        }.map { row in
            switch row.kind {
            case .custom, .ollama: row.endpoint.flatMap { LanguageModelProviderChoice.isLoopback($0) ? nil : $0.host() } ?? row.name
            case .openAI, .anthropic, .groq, .cerebras: row.kind.displayName
            }
        }
    }

    static let noticeRequired = AutomationError.precondition(
        "Transcripts would leave this Mac. Accept the notice first by picking the service once in Settings → AI → AI Services."
    )

    static func carriesAPIKey(_ value: AutomationValue) -> Bool {
        guard case .object(let fields) = value, case .string(let key)? = fields["apiKey"] else { return false }
        return !key.isEmpty
    }

    /// Test mode lets a script hand over a key with the row so a cloud service can be exercised
    /// without the keychain; the key goes to the in-memory store and is never echoed back.
    private static func storeTestKeys(
        from raw: [AutomationValue],
        services: [AIServiceConfig],
        model: AppModel
    ) async {
        guard model.mode == .test else { return }
        var written: Set<UUID> = []
        for (value, service) in zip(raw, services) {
            guard case .object(let fields) = value,
                  case .string(let key)? = fields["apiKey"],
                  !key.isEmpty,
                  let slot = service.keySlot
            else { continue }
            try? await model.apiKeyStore.set(key, for: slot)
            written.insert(service.id)
        }
        guard !written.isEmpty else { return }
        var updated = model.aiServices
        for index in updated.indices where written.contains(updated[index].id) {
            updated[index].hasKey = true
        }
        model.setAIServices(updated)
    }

    /// The services as the bridge reports them. The key itself never appears — only whether one is saved.
    static func aiServicesState(_ model: AppModel) -> AutomationValue {
        .array(model.aiServices.map { service in
            .object([
                "id": .string(service.id.uuidString),
                "kind": .string(service.kind.rawValue),
                "name": .string(service.name),
                "model": .string(service.model),
                "endpoint": service.endpoint.map { .string($0.absoluteString) } ?? .null,
                "hasKey": .bool(service.hasKey),
            ])
        })
    }
}
