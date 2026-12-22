import SwiftUI
import ParolaCore

struct SummaryPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.transcriptTextStep) private var textStep

    var body: some View {
        page
            .background(DS.Palette.page)
            .headerBandPage()
            .task { model.refreshAIAvailability() }
            .axBranch("Summary")
    }

    @ViewBuilder
    private var page: some View {
        if let summary = shownSummary {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    TranscriptTitleHeading()
                    SummaryRow(summary: summary)
                    if model.transcript?.isStaleAfterTrim(.summary) == true {
                        TrimStaleNote(part: .summary)
                            .padding(.bottom, DS.Spacing.regular)
                    }
                    SummaryBody(summary: summary)
                    if !summary.leftOut.isEmpty {
                        Label(SummaryLeftOut.text(summary.leftOut), systemImage: "text.badge.minus")
                            .font(DS.Font.secondary)
                            .foregroundStyle(DS.Color.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, DS.Spacing.large)
                            .axLeaf("Summary.Label.LeftOut")
                    }
                }
                .readingColumnFrame(textStep)
                .padding(.bottom, DS.Spacing.large)
            }
            .headerBandSource()
        } else {
            VStack(spacing: 0) {
                TranscriptTitleHeading()
                    .readingColumnFrame(textStep)
                state
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var shownSummary: Summary? {
        guard model.summaryError == nil, let summary = model.transcript?.summary, !SummaryBody.isEmpty(summary) else { return nil }
        return summary
    }

    @ViewBuilder
    private var state: some View {
        if let error = model.summaryError {
            SummaryError(message: error, offersSettings: model.resolvedLanguageModelChoice(for: .summary).isRemote) {
                model.summariseTranscript()
            }
        } else if model.transcript?.summary != nil {
            EmptyStateView(
                systemImage: DS.Symbol.summary,
                title: "No Summary",
                message: "The model didn't return a summary."
            )
        } else if model.transcript == nil {
            EmptyStateView(
                systemImage: "doc.text",
                title: "No Transcript",
                message: "Open a transcript to generate a summary."
            )
        } else if !model.isAIAvailable(for: .summary), let reason = model.aiUnavailableReason {
            SummaryUnavailable(reason: reason)
        } else {
            SummaryEmpty(
                isWorking: model.isSummarising,
                canSummarize: !model.isSummarising && model.isAIAvailable(for: .summary),
                onSummarize: { model.summariseTranscript() },
                onStop: { model.stopAIRun(.summary) }
            )
        }
    }
}

enum SummaryLeftOut {
    static func text(_ stretches: [Range<Double>], bundle: Bundle = .main) -> String {
        let spans = stretches.map { "\(Timecode.format($0.lowerBound))–\(Timecode.format($0.upperBound))" }.formatted(.list(type: .and))
        return String(localized: "Left out, because the model declined to read it: \(spans).", bundle: bundle)
    }
}
