import Foundation
import ParolaCore

extension Transcript {
    /// With `keepingChapters`, chapters the transcript already has win over the summary's.
    mutating func install(summary: Summary, keepingChapters: Bool) {
        var summary = summary
        if keepingChapters, !(chapters ?? []).isEmpty { summary.chapters = [] }
        install(summary: summary)
    }

    /// One chapter list from the moment a summary lands: the summary's own chapters, or the ones already kept when it brought none.
    mutating func install(summary: Summary) {
        var summary = summary
        if summary.chapters.isEmpty {
            summary.chapters = chapters ?? self.summary?.chapters ?? []
        }
        chapters = summary.chapters
        self.summary = summary
        clearStaleAfterTrim(.summary)
    }

    /// The chapters outlive the summary, so the inspector's Chapters keeps showing them.
    mutating func removeSummary() {
        if chapters == nil { chapters = summary?.chapters }
        summary = nil
        clearStaleAfterTrim(.summary)
    }
}

enum SummaryLeftOut {
    static func text(_ stretches: [Range<Double>], bundle: Bundle = .main) -> String {
        let spans = stretches.map { "\(Timecode.format($0.lowerBound))–\(Timecode.format($0.upperBound))" }.formatted(.list(type: .and))
        return String(localized: "Left out, because the model couldn't summarize it: \(spans).", bundle: bundle)
    }
}
