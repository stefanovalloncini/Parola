import SwiftUI
import ParolaCore

struct SummaryBody: View {
    let summary: Summary
    @Environment(AppModel.self) private var model
    @Environment(\.transcriptTextStep) private var textStep
    @Environment(\.serifTranscript) private var serif

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !summaryText.isEmpty {
                Text(summaryText)
                    .font(DS.Font.transcript(step: textStep, serif: serif))
                    .foregroundStyle(DS.Color.primaryText)
                    .lineSpacing(textStep.leading)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            if !summary.chapters.isEmpty {
                chaptersSection
            }
            if !summary.actionItems.isEmpty {
                actionItemsSection
            }
        }
    }

    private var summaryText: String {
        summary.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isEmpty(_ summary: Summary) -> Bool {
        summary.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && summary.chapters.isEmpty
    }

    private func sectionHeading(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(DS.Font.heading)
            .foregroundStyle(DS.Color.primaryText)
            .padding(.top, DS.Spacing.xlarge - DS.Spacing.tight)
            .padding(.bottom, DS.Spacing.small)
            .accessibilityAddTraits(.isHeader)
    }

    private var chaptersSection: some View {
        let playing = playingChapterIndex
        return VStack(alignment: .leading, spacing: 0) {
            sectionHeading("Chapters")
            ForEach(Array(summary.chapters.enumerated()), id: \.element.id) { index, chapter in
                SummaryChapterRow(
                    chapter: chapter,
                    isCurrent: index == playing,
                    showsHairline: index < summary.chapters.count - 1
                )
            }
        }
    }

    /// The chapter the playhead is in, read from the playing segment so it changes a few times a minute, not on every tick.
    private var playingChapterIndex: Int? {
        let playback = model.playback
        guard let id = playback.currentSegmentID,
              let start = playback.segments.first(where: { $0.id == id })?.start else { return nil }
        return summary.chapters.lastIndex { $0.start <= start + 0.5 }
    }

    private var actionItemsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeading("Action Items")
            VStack(alignment: .leading, spacing: DS.Spacing.small) {
                ForEach(Array(summary.actionItems.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(verbatim: "•")
                            .foregroundStyle(DS.Color.secondaryText)
                            .frame(width: 14, alignment: .leading)
                        itemText(item)
                    }
                }
            }
        }
    }

    private func itemText(_ line: String) -> some View {
        let parts = OverviewActionItems.split(line)
        var text = AttributedString(parts.task)
        if let name = parts.assignee {
            var lead = AttributedString(name + ": ")
            lead.font = .system(size: 15, weight: .semibold)
            text = lead + text
        }
        return Text(text)
            .font(.system(size: 15))
            .foregroundStyle(DS.Color.primaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }
}
