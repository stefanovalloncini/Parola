import SwiftUI
import ParolaCore

/// The one home for chapters. With no AI chapters it lists the outline the speaker turns give.
struct OverviewChapters: View {
    @Environment(AppModel.self) private var model
    @State private var showsWholeOutline = false
    @State private var current: Int?

    static let outlineLimit = 8

    /// Left out only when there is nothing to list and no AI run has left anything yet: Summarize writes the chapters too.
    static func shows(_ model: AppModel) -> Bool {
        if !model.smartChapters.isEmpty || model.isExtractingChapters || model.chaptersError != nil { return true }
        if outline(for: model).count >= 2 { return true }
        return model.features.isEnabled(.ai) && OverviewActionItems.hasAIResults(model)
    }

    static func outline(for model: AppModel) -> [TranscriptOutline.Entry] {
        model.inspectorOutline
    }

    var body: some View {
        OverviewSection(title: title, menu: menu) {
            if model.isExtractingChapters {
                OverviewProgressRow(text: "Generating chapters…", leaf: "Chapters.Button.Stop") {
                    model.stopAIRun(.chapters)
                }
            } else if !model.smartChapters.isEmpty {
                VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                    ForEach(Array(model.smartChapters.enumerated()), id: \.element.id) { index, chapter in
                        ChapterRow(start: chapter.start, title: chapter.title, isCurrent: index == current) { model.seekTo(chapter: chapter) }
                    }
                }
                .background(ChapterFollower(starts: model.smartChapters.map(\.start), current: $current))
                if let error = model.chaptersError {
                    AIStatusNote(message: error, kind: .failure)
                }
            } else {
                outlineRows
            }
        } actions: {
            ChapterActions()
        }
    }

    private var menu: SectionMenu? {
        model.smartChapters.isEmpty ? nil : SectionMenu(label: "Chapter Options", leaf: "Inspector.Menu.Chapters")
    }

    private var title: Text {
        if model.smartChapters.isEmpty {
            return Self.outline(for: model).count >= 2 ? Text("Outline") : Text("Chapters")
        }
        return Text("Chapters · \(model.smartChapters.count)")
    }

    @ViewBuilder
    private var outlineRows: some View {
        let outline = Self.outline(for: model)
        if outline.count >= 2 {
            let shown = showsWholeOutline ? outline : Array(outline.prefix(Self.outlineLimit))
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, entry in
                    ChapterRow(start: entry.start, title: entry.title, speaker: entry.speaker, isCurrent: index == current) {
                        model.seekTo(seconds: entry.start)
                    }
                }
            }
            .background(ChapterFollower(starts: outline.map(\.start), current: $current))
            if outline.count > Self.outlineLimit {
                Button(showsWholeOutline ? "Show Less" : "Show All") { showsWholeOutline.toggle() }
                    .buttonStyle(.plain)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.accentInk)
                    .axLeaf("Chapters.Button.ShowAll")
            }
        }
        if model.features.isEnabled(.ai) {
            Button("Generate Chapters") { model.extractSmartChapters() }
                .sheetButton()
                .controlSize(.small)
                .disabled(!model.isAIAvailable(for: .summary))
                .axLeaf("Chapters.Button.Generate")
            if !model.isAIAvailable(for: .summary), let reason = model.aiUnavailableReason {
                AIStatusNote(message: reason)
            } else if let error = model.chaptersError {
                AIStatusNote(message: error, kind: .failure)
            }
        } else if outline.count < 2 {
            Text("This transcript has no chapters.")
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
        }
    }
}

/// The Chapters ⋯ menu: run them again, or drop them.
struct ChapterActions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.features.isEnabled(.ai) {
            Button { model.extractSmartChapters() } label: { Label("Regenerate", systemImage: "arrow.clockwise") }
                .disabled(!model.isAIAvailable(for: .summary))
                .axLeaf("Chapters.Button.Regenerate")
        }
        Button { model.clearSmartChapters() } label: { Label("Clear", systemImage: "xmark.circle") }
            .axLeaf("Chapters.Button.Clear")
    }
}

/// Finds the chapter that holds the playhead. It sits in its own view, so the list redraws when the chapter changes, not on every sentence.
private struct ChapterFollower: View {
    let starts: [Double]
    @Binding var current: Int?
    @Environment(AppModel.self) private var model

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: model.currentSegmentID, initial: true) { _, id in
                let next = Self.index(in: starts, at: id.flatMap { id in model.transcript?.segments.first { $0.id == id }?.start })
                if next != current { current = next }
            }
            .accessibilityHidden(true)
    }

    /// The last chapter that starts at or before `time`; nil before the first one.
    static func index(in starts: [Double], at time: Double?) -> Int? {
        guard let time else { return nil }
        return starts.lastIndex { $0 <= time }
    }
}

private struct ChapterRow: View {
    let start: Double
    let title: String
    var speaker: String?
    var isCurrent = false
    let onJump: () -> Void

    @Environment(AppModel.self) private var model
    @State private var hovering = false

    var body: some View {
        Button(action: onJump) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
                Text(Timecode.format(start))
                    .font(model.monospacedTimestamps ? DS.Font.mono : DS.Font.secondaryDigits)
                    .foregroundStyle(isCurrent ? DS.Color.accentInk : DS.Color.secondaryText)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(isCurrent ? DS.Font.bodyStrong : DS.Font.body)
                        .foregroundStyle(isCurrent ? DS.Color.accentInk : DS.Color.primaryText)
                        .multilineTextAlignment(.leading)
                    if let speaker, let name = SegmentCard.speakerLabel(for: speaker) {
                        Text(name)
                            .font(DS.Font.caption)
                            .foregroundStyle(model.speakerColor(for: speaker))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, DS.Spacing.hair)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                .fill(hovering ? DS.Palette.surfaceHover : .clear)
                .padding(.horizontal, -DS.Spacing.tight)
        )
        .overlay(alignment: .leading) {
            if isCurrent {
                Capsule()
                    .fill(DS.Color.accentFill)
                    .frame(width: 2, height: 14)
                    .offset(x: -DS.Spacing.small - 2)
                    .accessibilityHidden(true)
            }
        }
        .rowStateAnimation(hovering)
        .rowStateAnimation(isCurrent)
        .accessibilityValue(isCurrent ? Text("Current chapter") : Text(verbatim: ""))
        .help("Jump to \(Timecode.format(start))")
        .axLeaf("Chapters.Button.Jump")
    }
}
