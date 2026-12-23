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
                MarkdownText(text: summaryText, style: style)
                    .foregroundStyle(DS.Color.primaryText)
            }
            if !summary.chapters.isEmpty {
                chaptersSection
            }
            if !summary.actionItems.isEmpty {
                actionItemsSection
            }
        }
    }

    private var style: MarkdownStyle { .reading(textStep, serif: serif) }

    private var summaryText: String {
        summary.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isEmpty(_ summary: Summary) -> Bool {
        summary.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && summary.chapters.isEmpty
    }

    private func sectionHeading(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(style.heading(level: 2))
            .foregroundStyle(DS.Color.primaryText)
            .padding(.top, style.gapOverHeading)
            .padding(.bottom, style.gapUnderHeading)
            .accessibilityAddTraits(.isHeader)
    }

    private var chaptersSection: some View {
        let playing = playingChapterIndex
        return VStack(alignment: .leading, spacing: 0) {
            sectionHeading("Chapters")
            ForEach(Array(summary.chapters.enumerated()), id: \.element.id) { index, chapter in
                SummaryChapterRow(
                    chapter: chapter,
                    style: style,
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
            MarkdownView(blocks: [.list(summary.actionItems.map(listItem))], style: style)
                .foregroundStyle(DS.Color.primaryText)
            if let entryID = model.selectedEntryID {
                AddToRemindersButton(entryID: entryID, place: .summary) { summary.actionItems.map(OverviewActionItems.item(from:)) }
                    .padding(.top, DS.Spacing.regular)
            }
        }
    }

    private func listItem(_ line: String) -> MarkdownListItem<AttributedString> {
        let parts = OverviewActionItems.split(line)
        var words = AttributedString(parts.task)
        if let name = parts.assignee {
            var lead = AttributedString(name + ": ")
            lead.font = style.strong
            words = lead + words
        }
        return MarkdownListItem(marker: .bullet, level: 0, words: words)
    }
}
