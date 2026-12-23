import SwiftUI
import ParolaCore

/// The summary's first lines and the way to the rest, or the one button that writes it.
struct OverviewSummary: View {
    @Environment(AppModel.self) private var model

    static let excerptLines = 4

    private var summaryText: String? {
        guard let text = model.transcript?.summary?.text else { return nil }
        let excerpt = Self.excerpt(of: text)
        return excerpt.isEmpty ? nil : excerpt
    }

    /// The opening words as plain lines, without Markdown marks and the blank lines between blocks.
    static func excerpt(of text: String) -> String {
        ReadingScriptBuilder.strippingMarkdown(text)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    var body: some View {
        OverviewSection(title: Text("Summary")) {
            if model.isSummarising {
                OverviewProgressRow(text: "Generating summary…", leaf: "Overview.Button.StopSummary") {
                    model.stopAIRun(.summary)
                }
            } else if let summaryText {
                excerpt(summaryText, byline: model.transcript?.summary?.byline)
            } else if let error = model.summaryError {
                VStack(alignment: .leading, spacing: DS.Spacing.small) {
                    AIStatusNote(message: error, kind: .failure)
                    Button("Retry") { model.summariseTranscript() }
                        .sheetButton()
                        .controlSize(.small)
                        .axLeaf("Overview.Button.RetrySummary")
                }
                .inspectorRow(vertical: DS.Spacing.small)
            } else if !model.isAIAvailable(for: .summary), let reason = model.aiUnavailableReason {
                AIStatusNote(message: reason)
                    .inspectorRow(vertical: DS.Spacing.small)
            } else {
                VStack(alignment: .leading, spacing: DS.Spacing.small) {
                    Text("Choose Summarize to get a short overview with chapter markers you can jump to.")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Summarize") { model.summariseTranscript() }
                        .sheetButton()
                        .controlSize(.small)
                        .axLeaf("Overview.Button.Summarize")
                }
                .inspectorRow(vertical: DS.Spacing.small)
            }
        }
    }

    @ViewBuilder
    private func excerpt(_ text: String, byline: String?) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            Text(text)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.primaryText)
                .lineSpacing(2)
                .lineLimit(Self.excerptLines)
            if let byline {
                Text(verbatim: byline)
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .inspectorRow(vertical: DS.Spacing.small)
        if model.canShow(.summary) {
            Button { model.setTranscriptPaneMode(.summary) } label: {
                HStack(spacing: DS.Spacing.small) {
                    Text("Show Summary")
                        .foregroundStyle(DS.Color.accentInk)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.secondaryText)
                        .accessibilityHidden(true)
                }
                .font(DS.Font.body)
            }
            .buttonStyle(InspectorRowButtonStyle())
            .accessibilityLabel(Text("Show Summary"))
            .axLeaf("Overview.Button.ShowSummary")
        }
    }
}
