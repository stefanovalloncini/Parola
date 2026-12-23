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
    /// Set when snippets went into the text.
    public var holdsSnippets: Bool
    /// The id of the prompt that was run on the words; nil on Voice.
    public var styleID: String?

    public init(
        text: String, cleanedUp: Bool = false, cleanupFailure: DictationCleanupFailure? = nil, edit: DictationEdit? = nil,
        holdsSnippets: Bool = false, styleID: String? = nil
    ) {
        self.text = text
        self.cleanedUp = cleanedUp
        self.cleanupFailure = cleanupFailure
        self.edit = edit
        self.holdsSnippets = holdsSnippets
        self.styleID = styleID
    }

    /// The text without the whitespace at its ends, unless that belongs to the selection an edit replaces or to a snippet.
    public var textToInsert: String {
        edit == nil && !holdsSnippets ? text.trimmingCharacters(in: .whitespacesAndNewlines) : text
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
    /// The reply lost, repeated or changed the mark a snippet goes in place of.
    case snippetNotKept
    /// The reply lost, changed or made up a number, a date, a name or an address, and so did a second one.
    case factsNotKept
    /// The reply stopped at the model's length limit.
    case replyCutOff
    /// The take was meant for another language.
    case notTranslated(DictationTranslationFailure)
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
        case .snippetNotKept: "snippetNotKept"
        case .factsNotKept: "factsNotKept"
        case .replyCutOff: "replyCutOff"
        case .notTranslated: "notTranslated"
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
        case "snippetNotKept": self = .snippetNotKept
        case "factsNotKept": self = .factsNotKept
        case "replyCutOff": self = .replyCutOff
        case "notTranslated": self = (try? container.decode(DictationTranslationFailure.self, forKey: key)).map(Self.notTranslated) ?? .unknown
        case "serviceFailed":
            let payload = try? container.nestedContainer(keyedBy: Key.self, forKey: key)
            self = .serviceFailed(service: (try? payload?.decodeIfPresent(String.self, forKey: Key("service"))) ?? nil)
        default: self = .unknown
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        if case .notTranslated(let reason) = self {
            try container.encode(reason, forKey: Key(name))
            return
        }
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
