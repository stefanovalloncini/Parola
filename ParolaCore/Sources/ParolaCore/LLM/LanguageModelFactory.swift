import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

public enum LanguageModelFactory {
    public enum Failure: LocalizedError, CustomStringConvertible, Sendable {
        case notAvailable(String)

        public var description: String {
            switch self {
            case .notAvailable(let reason): return "Language model unavailable: \(reason)"
            }
        }

        /// The reason alone: it is already a sentence written for the person reading it.
        public var errorDescription: String? {
            switch self {
            case .notAvailable(let reason): return reason
            }
        }
    }

    public static let defaultInstructions = "You're a helpful assistant."

    /// Builds the model picked for `task`, or the on-device one when nothing is picked.
    /// A remote choice refused by policy throws rather than quietly answering on device.
    public static func make(
        for task: LanguageModelTask,
        selection: LanguageModelSelection,
        instructions: String? = nil,
        keyStore: any APIKeyStore = KeychainAPIKeyStore.shared,
        managed: ManagedConfiguration = .shared,
        clock: any Clock<Duration> = ContinuousClock()
    ) async throws -> any LanguageModel {
        let choice = selection[task]
        let instructions = instructions ?? defaultInstructions
        switch choice {
        case .onDevice:
            return try await makeOnDevice(instructions: instructions, clock: clock)
        case .cloud(let provider, let model):
            return try await makeBYOKCloud(
                provider: provider,
                model: model,
                instructions: instructions,
                keyStore: keyStore,
                managed: managed,
                clock: clock
            )
        case .ollama(let endpoint, let model):
            if choice.isRemote && managed.disableCloudLLM {
                throw CloudLLMError.disabledByPolicy
            }
            return try await makeOllama(
                model: model,
                endpoint: endpoint,
                instructions: instructions,
                clock: clock
            )
        case .custom(let baseURL, let model):
            return try await makeCustomEndpoint(
                baseURL: baseURL,
                model: model,
                instructions: instructions,
                keyStore: keyStore,
                managed: managed,
                clock: clock
            )
        case .localModel:
            throw LocalModelError.notInThisBuild
        }
    }

    public static func makeBYOKCloud(
        provider: CloudLLMProviderID,
        model: String? = nil,
        instructions: String = defaultInstructions,
        keyStore: APIKeyStore = KeychainAPIKeyStore.shared,
        managed: ManagedConfiguration = .shared,
        clock: any Clock<Duration> = ContinuousClock()
    ) async throws -> any LanguageModel {
        if let mockProvider = MockLanguageModelStore.Provider(cloudProviderID: provider),
           let mock = await MockLanguageModelStore.shared.resolve(for: mockProvider) {
            return await MockLanguageModelStore.shared.model(for: mockProvider, response: mock, clock: clock)
        }
        if managed.disableCloudLLM {
            throw CloudLLMError.disabledByPolicy
        }
        guard CloudLanguageModel.isSupported(provider) else {
            throw CloudLLMError.unsupportedProvider(provider)
        }
        guard let key = try await keyStore.get(for: provider), !key.isEmpty else {
            throw CloudLLMError.missingAPIKey(provider)
        }
        return CloudLanguageModel(provider: provider, model: model, apiKey: key, instructions: instructions)
    }

    /// An OpenAI-compatible server the user runs or pays for themselves. Its key, when it wants one,
    /// lives under its host's slot (see ``CloudLLMProviderID/customEndpoint(baseURL:)``).
    public static func makeCustomEndpoint(
        baseURL: URL,
        model: String,
        instructions: String = defaultInstructions,
        keyStore: any APIKeyStore = KeychainAPIKeyStore.shared,
        managed: ManagedConfiguration = .shared,
        clock: any Clock<Duration> = ContinuousClock()
    ) async throws -> any LanguageModel {
        if let mock = await MockLanguageModelStore.shared.resolve(for: .custom) {
            return await MockLanguageModelStore.shared.model(for: .custom, response: mock, clock: clock)
        }
        let isRemote = LanguageModelProviderChoice.custom(baseURL: baseURL, model: model).isRemote
        if managed.disableCloudLLM && isRemote {
            throw CloudLLMError.disabledByPolicy
        }
        if !isRemote { try await OllamaCatalog.refuseOnlineModel(model, behind: baseURL) }
        let key = try await keyStore.customEndpointKey(for: baseURL)
        return CloudLanguageModel(
            openAICompatibleBaseURL: baseURL,
            model: model,
            apiKey: key,
            instructions: instructions
        )
    }

    public static func makeOllama(
        model: String = "llama3",
        endpoint: URL = URL(string: "http://localhost:11434")!,
        instructions: String = defaultInstructions,
        contextTokens: Int = 8192,
        clock: any Clock<Duration> = ContinuousClock()
    ) async throws -> any LanguageModel {
        if let mock = await MockLanguageModelStore.shared.resolve(for: .ollama) {
            return await MockLanguageModelStore.shared.model(for: .ollama, response: mock, clock: clock)
        }
        if !LanguageModelProviderChoice.ollama(endpoint: endpoint, model: model).isRemote {
            try await OllamaCatalog.confirmRunsHere(model, at: endpoint)
        }
        return OllamaLanguageModel(model: model, endpoint: endpoint, instructions: instructions, contextTokens: contextTokens)
    }

    /// Why the on-device model is unavailable, in a form safe to log: `unavailableMessage`'s copy
    /// is written for a person, not for an export.
    public enum OnDeviceUnavailability: String, LogSafe {
        case deviceNotEligible
        case notEnabled
        case modelNotReady
        case osTooOld
        case unknown

        public var logToken: String { rawValue }
    }

    static func unavailability() -> OnDeviceUnavailability {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, visionOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .unknown
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible: return .deviceNotEligible
                case .appleIntelligenceNotEnabled: return .notEnabled
                case .modelNotReady: return .modelNotReady
                @unknown default: return .unknown
                }
            }
        }
        #endif
        return .osTooOld
    }

    /// Why the on-device model can't serve a request right now, for an app that shows each case differently; nil when it can.
    public static func onDeviceObstacle() -> OnDeviceUnavailability? {
        onDeviceUnavailableReason() == nil ? nil : unavailability()
    }

    /// True when the on-device model can't serve a request and waiting won't change that: the device,
    /// the OS or the Apple Intelligence setting rules it out. A model still downloading is not out of reach.
    public static func onDeviceIsOutOfReach() -> Bool {
        switch unavailability() {
        case .deviceNotEligible, .notEnabled, .osTooOld: return true
        case .modelNotReady, .unknown: return false
        }
    }

    /// Whether the on-device model can serve a request right now, and why not when it can't.
    public enum OnDeviceAvailability: Sendable, Equatable {
        case available
        case unavailable(reason: String)

        public var isAvailable: Bool {
            if case .available = self { return true }
            return false
        }

        public var reason: String? {
            if case .unavailable(let reason) = self { return reason }
            return nil
        }
    }

    /// Cheap enough to call whenever a view appears: it reads cached system state, it doesn't load the model.
    public static func onDeviceAvailability() async -> OnDeviceAvailability {
        if await onDeviceIsMocked() { return .available }
        return onDeviceUnavailableReason().map { .unavailable(reason: $0) } ?? .available
    }

    /// Why the on-device model can't serve a request right now, in words for a person; nil when it can.
    static func onDeviceUnavailableReason() -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, visionOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return nil
            case .unavailable(let reason):
                return unavailableMessage(for: reason)
            @unknown default:
                return FixedFailureText.appleIntelligenceUnavailable
            }
        }
        #endif
        return FixedFailureText.appleIntelligenceNeedsNewerOS
    }

    /// The one check every on-device path makes before it talks to the model, and the one error it throws.
    static func requireOnDevice() throws {
        guard let reason = onDeviceUnavailableReason() else { return }
        ParolaLog.notice(.ai, "on-device model unavailable: \(Self.unavailability())")
        throw Failure.notAvailable(reason)
    }

    /// Whether a test stands in for the on-device model. The structured paths can't use a stand-in, so they answer as text.
    static func onDeviceIsMocked() async -> Bool {
        await MockLanguageModelStore.shared.resolve(for: .foundation) != nil
    }

    public static func makeOnDevice(
        instructions: String = defaultInstructions,
        clock: any Clock<Duration> = ContinuousClock()
    ) async throws -> any LanguageModel {
        if let mock = await MockLanguageModelStore.shared.resolve(for: .foundation) {
            await MockLanguageModelStore.shared.recordInstructions(instructions, for: .foundation)
            return await MockLanguageModelStore.shared.model(for: .foundation, response: mock, clock: clock)
        }
        try requireOnDevice()
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, visionOS 26.0, *) {
            return FoundationLanguageModel(instructions: instructions)
        }
        #endif
        throw Failure.notAvailable(FixedFailureText.appleIntelligenceNeedsNewerOS)
    }

    /// Whether `error` says the input was too long for the model's window, in any provider's words.
    public static func isContextOverflow(_ error: any Error) -> Bool {
        if case CloudLLMError.tokenBudgetExceeded = error { return true }
        if case LocalModelError.promptTooLong = error { return true }
        #if canImport(FoundationModels)
        if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *),
           let failure = error as? LanguageModelError, case .contextSizeExceeded = failure {
            return true
        }
        if #available(macOS 26.0, iOS 26.0, visionOS 26.0, *),
           let failure = error as? LanguageModelSession.GenerationError, case .exceededContextWindowSize = failure {
            return true
        }
        #endif
        return false
    }

    /// Whether the on-device model refused to answer or its safety check stopped the request.
    public static func isDeclined(_ error: any Error) -> Bool {
        #if canImport(FoundationModels)
        if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *), let failure = error as? LanguageModelError {
            switch failure {
            case .refusal, .guardrailViolation: return true
            default: return false
            }
        }
        if #available(macOS 26.0, iOS 26.0, visionOS 26.0, *), let failure = error as? LanguageModelSession.GenerationError {
            switch failure {
            case .refusal, .guardrailViolation: return true
            default: return false
            }
        }
        #endif
        return false
    }

    #if canImport(FoundationModels)
    /// Human, actionable copy for each reason Apple Intelligence can be unavailable.
    @available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
    public static func unavailableMessage(for reason: SystemLanguageModel.Availability.UnavailableReason) -> String {
        switch reason {
        case .deviceNotEligible:
            return FixedFailureText.appleIntelligenceUnsupportedDevice
        case .appleIntelligenceNotEnabled:
            return FixedFailureText.appleIntelligenceOff
        case .modelNotReady:
            return FixedFailureText.appleIntelligencePreparing
        @unknown default:
            return FixedFailureText.appleIntelligenceUnavailable
        }
    }
    #endif
}
