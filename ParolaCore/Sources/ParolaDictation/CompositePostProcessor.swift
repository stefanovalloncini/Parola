import Foundation

public struct CompositePostProcessor: TextPostProcessor {
    public let processors: [any TextPostProcessor]

    public init(_ processors: [any TextPostProcessor]) {
        self.processors = processors
    }

    public func process(_ text: String) async -> String {
        var out = text
        for processor in processors {
            out = await processor.process(out)
        }
        return out
    }

    public func processReporting(_ text: String) async -> ProcessedText {
        var out = ProcessedText(text: text)
        for processor in processors {
            let step = await processor.processReporting(out.text)
            out = ProcessedText(
                text: step.text,
                cleanedUp: step.cleanedUp || out.cleanedUp,
                cleanupFailure: step.cleanupFailure ?? out.cleanupFailure,
                holdsSnippets: step.holdsSnippets || out.holdsSnippets,
                styleID: step.styleID ?? out.styleID
            )
        }
        return out
    }
}
