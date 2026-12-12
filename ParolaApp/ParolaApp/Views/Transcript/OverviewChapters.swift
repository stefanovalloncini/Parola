import SwiftUI
import ParolaCore

/// The one home for chapters and flags, in time order. With neither it lists the outline the speaker turns give.
struct OverviewChapters: View {
    @Environment(AppModel.self) private var model
    @State private var showsWholeOutline = false
    @State private var current: Int?
    @State private var renaming: Rename?
    @State private var draftName = ""

    /// A chapter or a flag whose name the alert is asking for.
    enum Rename: Equatable {
        case chapter(Chapter.ID)
        case flag(EntryFlag.ID)
    }

    /// One row of the list: a chapter, or a flag between them.
    enum Mark: Identifiable {
        case chapter(Chapter)
        case flag(EntryFlag)

        var id: String {
            switch self {
            case .chapter(let chapter): "chapter-\(chapter.id)"
            case .flag(let flag): "flag-\(flag.id.uuidString)"
            }
        }

        var start: Double {
            switch self {
            case .chapter(let chapter): chapter.start
            case .flag(let flag): flag.time
            }
        }
    }

    /// Chapters and flags by time; a flag at a chapter's start comes after its heading.
    static func marks(chapters: [Chapter], flags: [EntryFlag]) -> [Mark] {
        let all = chapters.map(Mark.chapter) + flags.map(Mark.flag)
        return all.enumerated().sorted { lhs, rhs in
            if lhs.element.start != rhs.element.start { return lhs.element.start < rhs.element.start }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    static let outlineLimit = 8

    /// Left out only when there is nothing to list and no AI run has left anything yet: Summarize writes the chapters too.
    static func shows(_ model: AppModel) -> Bool {
        if !model.smartChapters.isEmpty || !model.selectedEntryFlags.isEmpty || model.isExtractingChapters || model.chaptersError != nil {
            return true
        }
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
            } else if !model.smartChapters.isEmpty || !model.selectedEntryFlags.isEmpty {
                markRows
                if let error = model.chaptersError {
                    AIStatusNote(message: error, kind: .failure)
                }
                if model.smartChapters.isEmpty {
                    generateButton
                }
            } else {
                outlineRows
            }
        } actions: {
            ChapterActions()
        }
        .alert(renameTitle, isPresented: isRenaming) {
            TextField("Name", text: $draftName)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Rename") { commitRename() }
        }
    }

    private var markRows: some View {
        let marks = Self.marks(chapters: model.smartChapters, flags: model.selectedEntryFlags)
        return VStack(alignment: .leading, spacing: DS.Spacing.hair) {
            ForEach(Array(marks.enumerated()), id: \.element.id) { index, mark in
                switch mark {
                case .chapter(let chapter):
                    ChapterRow(start: chapter.start, title: chapter.title, isCurrent: index == current) { model.seekTo(chapter: chapter) }
                        .contextMenu { MenuActionGroups(groups: [chapterItems(chapter)]).menuIcons() }
                        .menuAccessibility([chapterItems(chapter)])
                case .flag(let flag):
                    FlagRow(flag: flag, isCurrent: index == current) { model.seekTo(seconds: flag.time) }
                        .contextMenu { MenuActionGroups(groups: [flagItems(flag)]).menuIcons() }
                        .menuAccessibility([flagItems(flag)])
                }
            }
        }
        .background(ChapterFollower(starts: marks.map(\.start), current: $current))
    }

    private func chapterItems(_ chapter: Chapter) -> [MenuActionItem] {
        ChapterMenu(chapter: chapter, host: .main(model), model: model) {
            draftName = chapter.title
            renaming = .chapter(chapter.id)
        }.items
    }

    private func flagItems(_ flag: EntryFlag) -> [MenuActionItem] {
        let model = model
        var items: [MenuActionItem] = []
        if model.player != nil {
            items.append(MenuActionItem(id: "play", title: Text("Play from Here"), symbol: "play", leaf: "Flag.MenuItem.Play") {
                model.seekTo(seconds: flag.time)
            })
        }
        items.append(MenuActionItem(id: "rename", title: Text("Rename Flag…"), symbol: "pencil", leaf: "Flag.MenuItem.Rename") {
            draftName = flag.label ?? ""
            renaming = .flag(flag.id)
        })
        items.append(MenuActionItem(
            id: "startChapter", title: Text("Start Chapter Here"), symbol: "text.line.first.and.arrowtriangle.forward",
            leaf: "Flag.MenuItem.StartChapter"
        ) {
            model.startChapter(at: flag.time, title: flag.label ?? Self.chapterTitle(at: flag.time, in: model))
        })
        items.append(MenuActionItem(id: "delete", title: Text("Delete Flag"), symbol: "trash", isDestructive: true, leaf: "Flag.MenuItem.Delete") {
            model.deleteFlag(flag.id)
        })
        return items
    }

    private static func chapterTitle(at time: Double, in model: AppModel) -> String {
        let segment = model.transcript?.segments.first { $0.end > time && !$0.text.allSatisfy(\.isWhitespace) }
        return AppModel.chapterTitle(openingWith: segment?.text ?? "")
    }

    private var renameTitle: Text {
        if case .flag = renaming { return Text("Rename Flag") }
        return Text("Rename Chapter")
    }

    private var isRenaming: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private func commitRename() {
        switch renaming {
        case .chapter(let id): model.renameChapter(id, to: draftName)
        case .flag(let id): model.renameFlag(id, to: draftName)
        case nil: break
        }
        renaming = nil
    }

    @ViewBuilder
    private var generateButton: some View {
        if model.features.isEnabled(.ai) {
            Button("Generate Chapters") { model.extractSmartChapters() }
                .sheetButton()
                .controlSize(.small)
                .disabled(!model.isAIAvailable(for: .summary))
                .axLeaf("Chapters.Button.Generate")
        }
    }

    private var menu: SectionMenu? {
        model.smartChapters.isEmpty ? nil : SectionMenu(label: "Chapter Options", leaf: "Inspector.Menu.Chapters")
    }

    private var title: Text {
        let flags = model.selectedEntryFlags.count
        if flags > 0 {
            return model.smartChapters.isEmpty ? Text("Flags · \(flags)") : Text("Flags & Chapters")
        }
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

/// The Chapters ⋯ menu: start one at the playhead, run them again, or drop them.
struct ChapterActions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.startChapterAtPlayhead() } label: { Label("Start Chapter at Playhead", systemImage: "text.line.first.and.arrowtriangle.forward") }
            .disabled(model.player == nil)
            .axLeaf("Chapters.Button.StartChapter")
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
struct ChapterFollower: View {
    let starts: [Double]
    @Binding var current: Int?
    @Environment(AppModel.self) private var model

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: model.currentSegmentID, initial: true) { follow() }
            // A mark added or removed above the playhead shifts the indices under an unchanged line.
            .onChange(of: starts) { follow() }
            .accessibilityHidden(true)
    }

    private func follow() {
        let id = model.currentSegmentID
        let next = Self.index(in: starts, at: id.flatMap { id in model.transcript?.segments.first { $0.id == id }?.start })
        if next != current { current = next }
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
                    .font(model.settings.monospacedTimestamps ? DS.Font.mono : DS.Font.secondaryDigits)
                    .foregroundStyle(isCurrent ? DS.Color.accentInk : DS.Color.secondaryText)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(isCurrent ? DS.Font.bodyStrong : DS.Font.body)
                        .foregroundStyle(isCurrent ? DS.Color.accentInk : DS.Color.primaryText)
                        .multilineTextAlignment(.leading)
                    if let speaker, let name = SegmentCard.speakerLabel(for: speaker) {
                        Text(name)
                            .font(DS.Font.caption)
                            .foregroundStyle(model.peopleController.speakerColor(for: speaker))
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

private struct FlagRow: View {
    let flag: EntryFlag
    var isCurrent = false
    let onJump: () -> Void

    @Environment(AppModel.self) private var model
    @State private var hovering = false

    var body: some View {
        Button(action: onJump) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
                Text(Timecode.format(flag.time))
                    .font(model.settings.monospacedTimestamps ? DS.Font.mono : DS.Font.secondaryDigits)
                    .foregroundStyle(isCurrent ? DS.Color.accentInk : DS.Color.secondaryText)
                Image(systemName: "flag.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(DS.Palette.warning)
                    .accessibilityHidden(true)
                Text(flag.label ?? String(localized: "Flag"))
                    .font(DS.Font.secondary)
                    .foregroundStyle(flag.label == nil ? DS.Color.secondaryText : DS.Color.primaryText)
                    .multilineTextAlignment(.leading)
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
        .rowStateAnimation(hovering)
        .accessibilityLabel(flag.label.map { Text("Flag at \(Timecode.format(flag.time)): \($0)") } ?? Text("Flag at \(Timecode.format(flag.time))"))
        .help("Jump to \(Timecode.format(flag.time))")
        .axLeaf("Flags.Button.Jump")
    }
}
