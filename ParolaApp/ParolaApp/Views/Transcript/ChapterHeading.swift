import SwiftUI
import ParolaCore

/// A chapter's items, in the heading's menu and the inspector row's; a viewer offers Play alone.
@MainActor
struct ChapterMenu {
    let chapter: Chapter
    let host: TranscriptHost
    let model: AppModel
    let rename: () -> Void

    var items: [MenuActionItem] {
        var items: [MenuActionItem] = []
        let playback = host.playback
        let start = chapter.start
        if playback.player != nil {
            items.append(MenuActionItem(id: "play", title: Text("Play from Here"), symbol: "play", leaf: "Chapter.MenuItem.Play") {
                playback.seekAndPlay(seconds: start)
            })
        }
        guard host.isEditable else { return items }
        let model = model
        let id = chapter.id
        items.append(MenuActionItem(id: "rename", title: Text("Rename Chapter…"), symbol: "pencil", leaf: "Chapter.MenuItem.Rename", perform: rename))
        items.append(MenuActionItem(
            id: "moveStart", title: Text("Move Start to Playhead"), symbol: "arrow.right.to.line",
            isEnabled: { playback.player != nil }, leaf: "Chapter.MenuItem.MoveStart"
        ) { model.moveChapterStartToPlayhead(id) })
        items.append(MenuActionItem(
            id: "delete", title: Text("Delete Chapter"), symbol: "trash", isDestructive: true, leaf: "Chapter.MenuItem.Delete"
        ) { model.deleteChapter(id) })
        return items
    }
}

/// A chapter's title over the line it starts at, in both layouts; the main window renames it in place.
struct ChapterHeading: View {
    let host: TranscriptHost
    let chapter: Chapter
    var inset: CGFloat = 0

    @Environment(AppModel.self) private var model
    @Environment(\.transcriptTextStep) private var textStep
    @State private var draft = ""
    @State private var hoveringTime = false
    @FocusState private var fieldFocused: Bool

    private var isRenaming: Bool {
        host.isEditable && model.renamingChapterID == chapter.id
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
            if isRenaming {
                TextField("Chapter Name", text: $draft)
                    .textFieldStyle(.plain)
                    .font(titleFont)
                    .focused($fieldFocused)
                    .onSubmit { commit() }
                    .onExitCommand { model.renamingChapterID = nil }
                    .onChange(of: fieldFocused) { _, focused in
                        if !focused, isRenaming { commit() }
                    }
                    .onAppear {
                        draft = chapter.title
                        fieldFocused = true
                    }
                    .onDisappear { commit() }
                    .axLeaf("Chapter.Field.Name")
            } else {
                Text(chapter.title)
                    .font(titleFont)
                    .foregroundStyle(DS.Color.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture(count: 2) { if host.isEditable { model.renamingChapterID = chapter.id } }
            }
            if let time = model.settings.transcriptTimestamps.text(chapter.start) { timeButton(time) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, inset)
        .padding(.top, DS.Layout.turnGap)
        .padding(.bottom, DS.Spacing.tight)
        .contextMenu { MenuActionGroups(groups: [menu.items]).menuIcons() }
        .accessibilityElement(children: isRenaming ? .contain : .ignore)
        .accessibilityLabel(model.settings.transcriptTimestamps.text(chapter.start).map { Text("Chapter: \(chapter.title), \($0)") }
            ?? Text("Chapter: \(chapter.title)"))
        .accessibilityAddTraits(.isHeader)
        .menuAccessibility([menu.items])
        .axLeaf("Chapter.Heading")
    }

    private var titleFont: Font {
        DS.Font.transcriptChapter(step: textStep)
    }

    private var menu: ChapterMenu {
        ChapterMenu(chapter: chapter, host: host, model: model) { model.renamingChapterID = chapter.id }
    }

    private func timeButton(_ time: String) -> some View {
        Button { host.playback.seekAndPlay(seconds: chapter.start) } label: {
            Text(verbatim: time)
                .font(DS.Font.transcriptTimestamp(step: textStep, monospaced: model.settings.monospacedTimestamps))
                .foregroundStyle(hoveringTime ? DS.Color.primaryText : DS.Color.secondaryText)
                .underline(hoveringTime)
        }
        .buttonStyle(.plain)
        .onHover { hoveringTime = $0 }
        .disabled(host.playback.player == nil)
        .help("Play from here")
        .axLeaf("Chapter.Button.SeekTimestamp")
    }

    private func commit() {
        guard isRenaming else { return }
        model.renameChapter(chapter.id, to: draft)
        model.renamingChapterID = nil
    }
}
