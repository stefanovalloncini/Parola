import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

public enum LogErrorKind {
    public static func describe(_ error: any Error) -> String {
        if error is CancellationError { return "cancelled" }
        if let parola = error as? ParolaError { return parola.logKind }
        if let urlError = error as? URLError {
            return urlError.code == .cancelled ? "cancelled" : "URLError.\(urlError.code.rawValue)"
        }
        if let name = appleIntelligenceCase(error) { return name }
        let bridged = error as NSError
        if type(of: error) is NSError.Type { return "\(bridged.domain).\(bridged.code)" }
        return "\(String(reflecting: type(of: error))).\(bridged.code)"
    }

    /// Bridged, Apple Intelligence errors read as a bare case number.
    private static func appleIntelligenceCase(_ error: any Error) -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *) {
            if let failure = error as? LanguageModelError { return "LanguageModelError.\(caseName(failure))" }
            if let failure = error as? LanguageModelSession.Error { return "LanguageModelSession.Error.\(caseName(failure))" }
            if let failure = error as? SystemLanguageModel.Error { return "SystemLanguageModel.Error.\(caseName(failure))" }
        }
        if #available(macOS 26.0, iOS 26.0, visionOS 26.0, *), let failure = error as? LanguageModelSession.GenerationError {
            return "GenerationError.\(caseName(failure))"
        }
        #endif
        return nil
    }

    #if canImport(FoundationModels)
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    private static func caseName(_ failure: LanguageModelError) -> String {
        switch failure {
        case .contextSizeExceeded: "contextSizeExceeded"
        case .rateLimited: "rateLimited"
        case .guardrailViolation: "guardrailViolation"
        case .refusal: "refusal"
        case .unsupportedCapability: "unsupportedCapability"
        case .unsupportedTranscriptContent: "unsupportedTranscriptContent"
        case .unsupportedGenerationGuide: "unsupportedGenerationGuide"
        case .unsupportedLanguageOrLocale: "unsupportedLanguageOrLocale"
        case .timeout: "timeout"
        default: "\((failure as NSError).code)"
        }
    }

    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    private static func caseName(_ failure: LanguageModelSession.Error) -> String {
        switch failure {
        case .concurrentRequests: "concurrentRequests"
        case .transcriptMutationWhileResponding: "transcriptMutationWhileResponding"
        @unknown default: "\((failure as NSError).code)"
        }
    }

    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    private static func caseName(_ failure: SystemLanguageModel.Error) -> String {
        switch failure {
        case .assetsUnavailable: "assetsUnavailable"
        @unknown default: "\((failure as NSError).code)"
        }
    }

    @available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
    private static func caseName(_ failure: LanguageModelSession.GenerationError) -> String {
        switch failure {
        case .exceededContextWindowSize: "exceededContextWindowSize"
        case .assetsUnavailable: "assetsUnavailable"
        case .guardrailViolation: "guardrailViolation"
        case .unsupportedGuide: "unsupportedGuide"
        case .unsupportedLanguageOrLocale: "unsupportedLanguageOrLocale"
        case .decodingFailure: "decodingFailure"
        case .rateLimited: "rateLimited"
        case .concurrentRequests: "concurrentRequests"
        case .refusal: "refusal"
        @unknown default: "\((failure as NSError).code)"
        }
    }
    #endif
}
