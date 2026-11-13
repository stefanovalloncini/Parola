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
        if let name = appleIntelligenceCase(error) { return "LanguageModelError.\(name)" }
        let bridged = error as NSError
        if type(of: error) is NSError.Type { return "\(bridged.domain).\(bridged.code)" }
        return "\(String(reflecting: type(of: error))).\(bridged.code)"
    }

    /// Bridged, Apple Intelligence errors read as a bare case number.
    private static func appleIntelligenceCase(_ error: any Error) -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *), let failure = error as? LanguageModelError {
            switch failure {
            case .contextSizeExceeded: return "contextSizeExceeded"
            case .rateLimited: return "rateLimited"
            case .guardrailViolation: return "guardrailViolation"
            case .refusal: return "refusal"
            case .unsupportedCapability: return "unsupportedCapability"
            case .unsupportedTranscriptContent: return "unsupportedTranscriptContent"
            case .unsupportedGenerationGuide: return "unsupportedGenerationGuide"
            case .unsupportedLanguageOrLocale: return "unsupportedLanguageOrLocale"
            case .timeout: return "timeout"
            default: return "\((failure as NSError).code)"
            }
        }
        #endif
        return nil
    }
}
