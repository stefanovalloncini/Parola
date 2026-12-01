import Foundation

public protocol TextPostProcessor: Sendable {
    func process(_ text: String) async -> String
    /// The text, and why a clean-up step meant to run left it as spoken.
    func processReporting(_ text: String) async -> ProcessedText
}

extension TextPostProcessor {
    public func processReporting(_ text: String) async -> ProcessedText {
        ProcessedText(text: await process(text))
    }
}

/// A post-processor's output: the text, and the reason when a dictation clean-up step ran and failed.
public struct ProcessedText: Sendable, Equatable {
    public var text: String
    public var cleanupFailure: DictationCleanupFailure?

    public init(text: String, cleanupFailure: DictationCleanupFailure? = nil) {
        self.text = text
        self.cleanupFailure = cleanupFailure
    }
}

/// Why a dictation's clean-up step left its text as spoken. A runner may throw one of these to name the service it called.
public enum DictationCleanupFailure: Error, Sendable, Equatable, Codable {
    case timedOut
    case modelUnavailable
    case serviceFailed(service: String?)
    case emptyReply
}

struct PassThroughPostProcessor: TextPostProcessor {
    init() {}
    func process(_ text: String) async -> String { text }
}
