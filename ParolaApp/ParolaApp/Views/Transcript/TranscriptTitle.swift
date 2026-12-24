import SwiftUI
import ParolaCore

/// The line under a transcript's name: when, how long, how many voices, which language, and the file when the name isn't its own.
enum TranscriptMeta {
    static func line(
        createdAt: Date?, seconds: Double?, speakers: Int, language: String?, fileName: String? = nil, bundle: Bundle = .main
    ) -> String {
        var parts: [String] = []
        if let createdAt {
            parts.append(AppFormat.dateAndTime(createdAt))
        }
        if let seconds, seconds > 0 {
            parts.append(AppFormat.duration(seconds: seconds, bundle: bundle))
        }
        if speakers > 1 {
            parts.append(String(localized: "\(speakers) speakers", bundle: bundle))
        }
        if let name = LanguageDisplay.name(for: language) {
            parts.append(name)
        }
        if let fileName {
            parts.append(fileName)
        }
        return parts.joined(separator: " · ")
    }

    @MainActor
    static func line(_ model: AppModel) -> String {
        let entry = model.selectedEntryID.flatMap { model.libraryEntry(id: $0) }
        return line(
            createdAt: entry?.createdAt,
            seconds: model.transcript?.durationSeconds,
            speakers: model.peopleController.transcriptSpeakers.count,
            language: model.transcript?.language,
            fileName: entry.flatMap { LibraryEntryDisplay.fileNameBehindAITitle(of: $0, showsAITitle: model.settings.showAITitles) }
        )
    }
}

/// A take's title without the note a take that never got words carries, and that note as a word for the meta line.
enum TranscriptTitleBlock {
    static func parts(of title: String) -> (name: String, state: String?) {
        for suffix in [AppModel.TakeTitleSuffix.notTranscribed, .transcriptionFailed, .interrupted] {
            let notes = [AppModel.takeTitle("", suffix: suffix).trimmingCharacters(in: .whitespaces), suffix.rawValue]
            for note in notes where title.hasSuffix(" " + note) {
                let word = String(note.dropFirst().dropLast())
                return (String(title.dropLast(note.count + 1)), word.prefix(1).uppercased() + word.dropFirst())
            }
        }
        return (title, nil)
    }

    /// The host of a web entry's link, without a leading "www.", and the link itself.
    static func source(_ link: String?) -> (host: String, url: URL)? {
        guard let link, let url = URL(string: link), let host = url.host(percentEncoded: false) else { return nil }
        return (host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host, url)
    }
}

/// The transcript's name at the top of its text, scrolling away with it, as a note's title does in Notes.
struct TranscriptTitleHeading: View {
    var gapBelow: CGFloat = DS.Layout.transcriptTitleGap

    @Environment(AppModel.self) private var model
    @Environment(TranscriptComparison.self) private var comparison: TranscriptComparison?
    @State private var editing: EditedTitle?
    @State private var draft = ""
    @State private var hovering = false
    @State private var folderMoveOpen = false
    @FocusState private var focused: Bool

    private struct EditedTitle {
        let entryID: LibraryEntry.ID
        let name: String
    }

    private var filedBadge: LibraryFolderBadge? {
        model.selectedEntryID.flatMap { model.libraryEntry(id: $0) }.flatMap { model.folderBadge(of: $0) }
    }

    var body: some View {
        let parts = TranscriptTitleBlock.parts(of: model.transcriptHeaderTitle)
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            title(parts.name)
            metaLine(state: parts.state)
            if let entryID = model.selectedEntryID { LivePassLine(entryID: entryID) }
            PreviousTranscriptLine()
            TrimmedLine()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, DS.Layout.transcriptTop)
        .padding(.bottom, gapBelow)
        .contextMenu { MenuActionGroups(groups: [menuItems]).menuIcons() }
        .onTranscriptReplaced { endRename(commit: true) }
        .accessibilityElement(children: editing != nil ? .contain : .combine)
        .accessibilityAddTraits(.isHeader)
        .menuAccessibility([menuItems])
        .axLeaf("Transcript.Heading.Title")
    }

    /// The right-click menu, which VoiceOver lists as the heading's actions too; Move to Folder… opens the folder chip's list.
    private var menuItems: [MenuActionItem] {
        let model = model
        var items = [
            MenuActionItem(
                id: "rename", title: Text("Rename…"), symbol: "pencil", isEnabled: { model.canRenameOpenTranscript },
                leaf: "Transcript.Heading.MenuItem.Rename"
            ) { model.renameRequests &+= 1 },
        ]
        if model.calendarMeetings.offersEvent(forEntryFrom: model.selectedEntrySourceLink) {
            items.append(MenuActionItem(
                id: "linkToEvent", title: Text("Link to Calendar Event…"), symbol: "calendar",
                isEnabled: { model.canRenameOpenTranscript }, leaf: "Transcript.Heading.MenuItem.LinkToCalendarEvent"
            ) { model.calendarMeetings.askForEvent(of: model.selectedEntryID.flatMap(model.libraryEntry(id:))) })
        }
        if filedBadge != nil {
            items.append(MenuActionItem(
                id: "move", title: Text("Move to Folder…"), symbol: "folder", leaf: "Transcript.Heading.MenuItem.Move"
            ) { folderMoveOpen = true })
        }
        if let comparison, model.openEntryPreviousTranscript != nil {
            items.append(MenuActionItem(
                id: "compare", title: Text("Compare with Previous"), symbol: "arrow.left.arrow.right",
                isEnabled: { model.canCompareWithPrevious }, leaf: "Transcript.Heading.MenuItem.Compare"
            ) { comparison.open(model) })
        }
        return items
    }

    /// A name longer than this takes the next size down, or it would fill the top of a small window.
    private static let longNameLength = 90

    static func type(for name: String) -> (font: Font, tracking: CGFloat) {
        name.count > longNameLength ? (DS.Font.title, 0) : (DS.Font.display, DS.Tracking.display)
    }

    @ViewBuilder
    private func title(_ name: String) -> some View {
        let (font, tracking) = Self.type(for: name)
        if editing != nil {
            TextField("Title", text: $draft)
                .textFieldStyle(.plain)
                .font(font)
                .tracking(tracking)
                .focused($focused)
                .onSubmit { endRename(commit: true) }
                .onKeyPress(.escape) {
                    endRename(commit: false)
                    return .handled
                }
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { endRename(commit: true) }
                }
                .onDisappear { endRename(commit: true) }
                .axLeaf("Transcript.TextField.Title")
        } else {
            Text(verbatim: name)
                .font(font)
                .tracking(tracking)
                .foregroundStyle(DS.Color.primaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, DS.Spacing.tight)
                .padding(.horizontal, DS.Spacing.snug)
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                        .fill(hovering && model.canRenameOpenTranscript ? DS.Palette.surfaceHover : .clear)
                )
                .padding(.vertical, -DS.Spacing.tight)
                .padding(.horizontal, -DS.Spacing.snug)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .onTapGesture { beginRename(name) }
                .animation(DS.Motion.rowState, value: hovering)
        }
    }

    private func metaLine(state: String?) -> some View {
        let line = TranscriptMeta.line(model)
        let entry = model.selectedEntryID.flatMap { model.libraryEntry(id: $0) }
        let source = TranscriptTitleBlock.source(entry?.sourceLink)
        let folder = entry.flatMap { model.folderBadge(of: $0) }
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            if let folder, let entry {
                FolderChip(badge: folder, entryID: entry.id, large: true, isOpen: $folderMoveOpen)
                    .padding(.trailing, DS.Spacing.small)
            }
            Text(verbatim: [line, state].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
            if let source {
                Text(verbatim: line.isEmpty && state == nil ? "" : " · ")
                Link(source.host, destination: source.url)
                    .foregroundStyle(DS.Color.accentInk)
                    .help(source.url.absoluteString)
            }
        }
        .font(DS.Font.secondary)
        .monospacedDigit()
        .foregroundStyle(DS.Color.secondaryText)
        .lineLimit(1)
    }

    private func beginRename(_ name: String) {
        guard model.canRenameOpenTranscript, let entryID = model.selectedEntryID else { return }
        draft = name
        editing = EditedTitle(entryID: entryID, name: name)
        Task { @MainActor in focused = true }
    }

    private func endRename(commit: Bool) {
        guard let edited = editing else { return }
        editing = nil
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard commit, !trimmed.isEmpty, trimmed != edited.name else { return }
        model.renameEntry(edited.entryID, to: trimmed)
    }
}

/// What Transcript ▸ Jump to Time… and Rename… open: the popover hangs from the top of the reading column.
struct TranscriptMenuPopovers: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var jumpOpen = false
    @State private var jumpDraft = ""
    @FocusState private var jumpFocused: Bool
    @State private var renamingEntryID: LibraryEntry.ID?
    @State private var renameDraft = ""

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                anchor.popover(isPresented: $jumpOpen, arrowEdge: .bottom) {
                    jumpPopover
                }
            }
            .onChange(of: model.jumpToTimeRequests) { _, _ in jumpOpen = true }
            .onChange(of: model.renameRequests) { _, _ in beginRename() }
            .onTranscriptReplaced { jumpOpen = false }
            .alert("Rename entry", isPresented: isRenaming, presenting: renamingEntryID) { entryID in
                TextField("Title", text: $renameDraft)
                Button("Cancel", role: .cancel) {}
                    .accessibilityIdentifier("alert.rename.cancel")
                Button("Rename") { model.renameEntry(entryID, to: renameDraft) }
                    .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("alert.rename.confirm")
            }
    }

    private var anchor: some View {
        Color.clear.frame(width: 1, height: 1)
    }

    private var isRenaming: Binding<Bool> {
        Binding(get: { renamingEntryID != nil }, set: { if !$0 { renamingEntryID = nil } })
    }

    private func beginRename() {
        guard model.canRenameOpenTranscript else { return }
        renameDraft = model.transcriptHeaderTitle
        renamingEntryID = model.selectedEntryID
    }

    private var jumpPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Jump to time").font(DS.Font.caption).foregroundStyle(DS.Color.secondaryText)
            HStack(spacing: 6) {
                TextField("mm:ss", text: $jumpDraft)
                    .textFieldStyle(.plain)
                    .focused($jumpFocused)
                    .fieldChrome(focused: jumpFocused)
                    .frame(width: 100)
                    .onSubmit { commitJump() }
                    .onAppear { jumpFocused = true }
                    .axLeaf("JumpToTime.TextField.Time")
                Button("Go", action: commitJump)
                    .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
                    .disabled(Timecode.parse(jumpDraft) == nil)
                    .axLeaf("JumpToTime.Button.Go")
            }
        }
        .padding(DS.Spacing.regular)
    }

    private func commitJump() {
        guard let seconds = Timecode.parse(jumpDraft) else { return }
        model.seekTo(seconds: seconds)
        jumpDraft = ""
        jumpOpen = false
    }
}

/// One `Bool` per crossing: the page title has scrolled 56 pt under the band, so the toolbar may carry the name.
struct TranscriptTitleAwayKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

extension View {
    func reportsTitleScroll(isActive: Bool) -> some View {
        modifier(TitleScrollReport(isActive: isActive))
    }
}

private struct TitleScrollReport: ViewModifier {
    let isActive: Bool
    @State private var isAway = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 56
            } action: { _, away in
                isAway = away
            }
            .preference(key: TranscriptTitleAwayKey.self, value: isActive && isAway)
    }
}
