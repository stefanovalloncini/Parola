import SwiftUI
import ParolaCore

/// A transcript's summary on its page: the text, what is left to do, and the chapters, each time a tap from its moment.
struct SummaryPane<Header: View>: View {
    let header: Header
    let summary: Summary?
    let title: String
    let isWriting: Bool
    let failure: String?
    let measure: CGFloat?
    @Binding var titleVisible: Bool
    /// Nil on a device that can't write one: a summary that came with its transcript is there to read.
    let write: (() -> Void)?
    let stop: () -> Void
    @Environment(PlaybackController.self) private var playback
    @Environment(\.dynamicTypeSize) private var typeSize

    private static var below: String { "below the header" }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.large) {
                    header
                    VStack(alignment: .leading, spacing: DS.Spacing.large) { content }
                        .id(Self.below)
                }
                .padding(.horizontal, DS.Layout.screenMargin + DS.Spacing.small)
                .padding(.bottom, DS.Spacing.large)
                .frame(maxWidth: measure ?? .infinity, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 56
            } action: { _, visible in
                titleVisible = visible
            }
            .onChange(of: isWriting) { _, _ in AccessibilityNotification.LayoutChanged().post() }
            // At these sizes the header fills the screen, and a tap on Summarize would seem to do nothing.
            .task { if typeSize.isAccessibilitySize { proxy.scrollTo(Self.below, anchor: .top) } }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let summary {
            if isWriting {
                progress
            } else if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            page(summary)
        } else if isWriting {
            progress
                .padding(.vertical, DS.Spacing.large)
        } else {
            nothing
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.regular) {
            HStack(spacing: DS.Spacing.regular) {
                ProgressView()
                Text("Writing the summary…").font(.headline)
            }
            Text("You can leave this page while it is written.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("Stop", action: stop)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
        }
    }

    private var nothing: some View {
        ContentUnavailableView {
            Label("No Summary", systemImage: "sparkles")
        } description: {
            if let failure { Text(verbatim: failure) }
        } actions: {
            if let write { Button("Try Again", action: write).buttonStyle(.bordered) }
        }
    }

    @ViewBuilder
    private func page(_ summary: Summary) -> some View {
        byline(summary)
        ReplyText(blocks: ChatMarkdown.blocks(summary.text))
        if !summary.actionItems.isEmpty {
            section("Action Items") {
                ReplyText(blocks: [.list(summary.actionItems.map { MarkdownListItem(marker: .bullet, level: 0, words: AttributedString($0)) })])
            }
        }
        if !summary.chapters.isEmpty {
            section("Chapters") { chapters(summary.chapters) }
        }
        if !summary.leftOut.isEmpty {
            Label(SummaryLeftOut.text(summary.leftOut), systemImage: "text.badge.minus")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func byline(_ summary: Summary) -> some View {
        let writer = summary.provider.isEmpty ? String(localized: "AI") : summary.provider
        let text = summary.page(actionItemsHeading: String(localized: "Action Items"))
        return HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.regular) {
            Text("Written by \(writer). Check names and numbers.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button { UIPasteboard.general.string = text } label: { Label("Copy", systemImage: "doc.on.doc") }
                ShareLink(item: text, subject: Text(verbatim: title)) { Label("Share", systemImage: "square.and.arrow.up") }
                if let write {
                    Divider()
                    Button(action: write) { Label("Write Again", systemImage: "arrow.clockwise") }
                        .disabled(isWriting)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(verbatim: "\(String(localized: "Summary")): \(String(localized: "More"))"))
        }
        .padding(.vertical, -DS.Spacing.regular)
    }

    private func section(_ heading: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            Text(heading)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func chapters(_ chapters: [Chapter]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(chapters) { chapter in
                if chapter.id != chapters.first?.id { Divider() }
                if playback.hasAudio {
                    Button { play(from: chapter.start) } label: { row(chapter) }
                        .buttonStyle(.plain)
                        .accessibilityHint(Text("Play from Here"))
                } else {
                    row(chapter)
                }
            }
        }
    }

    private func row(_ chapter: Chapter) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.hair))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: DS.Spacing.regular))
        return layout {
            Text(verbatim: ClockTime.string(chapter.start))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(playback.hasAudio ? DS.Color.accentInk : Color.secondary)
                .frame(minWidth: 48, alignment: .leading)
            Text(verbatim: chapter.title)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, DS.Spacing.small)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func play(from time: Double) {
        playback.seek(to: time)
        playback.play()
    }
}
