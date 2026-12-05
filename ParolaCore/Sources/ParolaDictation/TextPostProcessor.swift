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

/// A post-processor's output: the text, whether a clean-up step ran and produced it, and the reason when one ran and failed.
public struct ProcessedText: Sendable, Equatable {
    public var text: String
    public var cleanedUp: Bool
    public var cleanupFailure: DictationCleanupFailure?
    /// Set when the take was an edit by voice and the text is its result.
    public var edit: DictationEdit?

    public init(text: String, cleanedUp: Bool = false, cleanupFailure: DictationCleanupFailure? = nil, edit: DictationEdit? = nil) {
        self.text = text
        self.cleanedUp = cleanedUp
        self.cleanupFailure = cleanupFailure
        self.edit = edit
    }
}

/// Why a dictation's clean-up step left its text as spoken. A runner may throw one of these to name what it called.
/// A reason a later build added decodes as `unknown`, so its record still loads.
public enum DictationCleanupFailure: Error, Sendable, Equatable, Codable {
    case timedOut
    case modelUnavailable
    /// A cloud service was picked but could not be used, and the on-device model that stood in was not available.
    case fallbackUnavailable
    /// The on-device model was available but stopped before it finished.
    case modelStopped
    case serviceFailed(service: String?)
    case emptyReply
    case unknown

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ string: String) { stringValue = string }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    private var name: String {
        switch self {
        case .timedOut: "timedOut"
        case .modelUnavailable: "modelUnavailable"
        case .fallbackUnavailable: "fallbackUnavailable"
        case .modelStopped: "modelStopped"
        case .serviceFailed: "serviceFailed"
        case .emptyReply: "emptyReply"
        case .unknown: "unknown"
        }
    }

    public init(from decoder: any Decoder) throws {
        guard let container = try? decoder.container(keyedBy: Key.self), let key = container.allKeys.first else {
            self = .unknown
            return
        }
        switch key.stringValue {
        case "timedOut": self = .timedOut
        case "modelUnavailable": self = .modelUnavailable
        case "fallbackUnavailable": self = .fallbackUnavailable
        case "modelStopped": self = .modelStopped
        case "emptyReply": self = .emptyReply
        case "serviceFailed":
            let payload = try? container.nestedContainer(keyedBy: Key.self, forKey: key)
            self = .serviceFailed(service: (try? payload?.decodeIfPresent(String.self, forKey: Key("service"))) ?? nil)
        default: self = .unknown
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        var payload = container.nestedContainer(keyedBy: Key.self, forKey: Key(name))
        if case .serviceFailed(let service?) = self {
            try payload.encode(service, forKey: Key("service"))
        }
    }
}

struct PassThroughPostProcessor: TextPostProcessor {
    init() {}
    func process(_ text: String) async -> String { text }
}
