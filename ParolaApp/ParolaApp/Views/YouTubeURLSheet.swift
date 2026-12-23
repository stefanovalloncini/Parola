import SwiftUI
import ParolaCore

struct YouTubeURLSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft = LinkDraft()
    @State private var asksAboutMany = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        SheetFrame(
            title: "Transcribe Link",
            onClose: { dismiss() },
            content: { contentBody },
            footer: { footerBody }
        )
        .sheetDescription(Text("Paste one link or several, from YouTube or another site or straight to an audio or video file. Parola downloads the audio to this Mac."))
        .footerHasCancel()
        .onAppear {
            model.youtubeURLError = nil
            model.linkTools.refreshYtDlpAvailability()
            draft.open(
                with: model.linkQueue.takePrefill(), fetcher: model.linkFetcher,
                knownPages: model.linkQueue.knownPages(), policy: model.settings.duplicateImportPolicy
            )
            fieldFocused = true
        }
        .onDisappear { draft.close() }
        .onChange(of: model.linkTools.ytDlpAvailable) { _, available in
            if available { draft.readPlaylist() }
        }
        .confirmationDialog(Text("Transcribe \(draft.chosen.count) links?"), isPresented: $asksAboutMany) {
            Button("Transcribe") { queue() }
                .axLeaf("YouTube.Dialog.TranscribeMany")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They download and run one at a time, in the queue.")
        }
    }

    private var contentBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.regular) {
                VStack(alignment: .leading, spacing: DS.Spacing.tight) {
                    TextField("https://www.youtube.com/watch?v=…", text: $draft.text, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...8)
                        .focused($fieldFocused)
                        .fieldChrome(focused: fieldFocused)
                        .onKeyPress(.return, phases: .down, action: breakLine)
                        .onSubmit { submit(prefersExistingSubs: false) }
                        .onChange(of: draft.text) { _, _ in model.youtubeURLError = nil }
                        .axLeaf("YouTube.TextField.URL")
                    readout
                }

                if let error = model.youtubeURLError {
                    Text(error)
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.dangerText)
                        .fixedSize(horizontal: false, vertical: true)
                        .axLeaf("YouTube.Text.URLError")
                }

                if draft.playlistLink != nil, !needsTools { playlistRow }

                if let newest = matches.first {
                    HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
                        Text("You transcribed this link on \(LinkSearchPage.dateText(newest.createdAt)).")
                            .font(DS.Font.secondary)
                            .foregroundStyle(DS.Color.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .axLeaf("YouTube.Text.Duplicate")
                        Spacer(minLength: 0)
                        Button("Open") { model.openLinkSheetMatch(newest) }
                            .controlSize(.small)
                            .axLeaf("YouTube.Button.OpenDuplicate")
                    }
                    .padding(DS.Spacing.small)
                    .wellBackground(radius: DS.Radius.tile)
                }

                if several, !draft.known.isEmpty { knownRow }

                if needsTools {
                    LinkToolsSetupCard()
                }
            }
            .padding(DS.Spacing.regular)
        }
    }

    /// Under the field: how many links it holds, and what in it Parola won't take. Nothing for one plain link.
    @ViewBuilder
    private var readout: some View {
        let lines = LinkDraftCopy.lines(for: draft)
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                ForEach(lines, id: \.self) { line in
                    Text(verbatim: line)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.secondaryText)
            .accessibilityElement(children: .combine)
            .axLeaf("YouTube.Text.LinkCount")
        }
    }

    private var playlistRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
            switch draft.listing {
            case .none, .reading:
                ProgressView().controlSize(.small)
                Text("Reading the playlist…")
                    .foregroundStyle(DS.Color.secondaryText)
                    .axLeaf("YouTube.Text.ReadingPlaylist")
            case .read(let playlist) where playlist.videos.isEmpty:
                Text("This playlist has no videos Parola can open.")
                    .foregroundStyle(DS.Color.secondaryText)
                    .axLeaf("YouTube.Text.EmptyPlaylist")
            case .read(let playlist):
                VStack(alignment: .leading, spacing: DS.Spacing.small) {
                    Text(verbatim: playlist.title ?? playlist.videos[0].title ?? "")
                        .foregroundStyle(DS.Color.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if playlist.videos.count > 1 {
                        Picker("Videos", selection: $draft.takesWholePlaylist) {
                            Text("All \(playlist.videos.count) videos").tag(true)
                            Text("First video only").tag(false)
                        }
                        .pickerStyle(.radioGroup)
                        .labelsHidden()
                        .axLeaf("YouTube.Picker.Playlist")
                    }
                }
            case .failed(let message):
                Text(verbatim: message)
                    .foregroundStyle(DS.Color.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
                    .axLeaf("YouTube.Text.PlaylistError")
                Spacer(minLength: 0)
                Button("Try Again") { draft.readPlaylist() }
                    .controlSize(.small)
                    .axLeaf("YouTube.Button.ReadPlaylistAgain")
            }
        }
        .font(DS.Font.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Spacing.small)
        .wellBackground(radius: DS.Radius.tile)
    }

    private var knownRow: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            Text(verbatim: LinkDraftCopy.known(draft.known.count))
                .foregroundStyle(DS.Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .axLeaf("YouTube.Text.KnownLinks")
            Toggle(draft.known.count == 1 ? "Transcribe it again" : "Transcribe them again", isOn: $draft.repeatsKnown)
                .axLeaf("YouTube.Toggle.TranscribeKnown")
        }
        .font(DS.Font.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Spacing.small)
        .wellBackground(radius: DS.Radius.tile)
    }

    private var footerBody: some View {
        HStack(spacing: DS.Spacing.small) {
            Spacer(minLength: DS.Spacing.small)

            Button("Use Captions") { submit(prefersExistingSubs: true) }
                .sheetSecondaryAction()
                .disabled(disabled || several || !model.linkTools.ytDlpAvailable || draftIsDirectMedia)
                .help(several ? Text("Captions come from one link at a time.") : Text(verbatim: ""))
                .axLeaf("YouTube.Button.UseCaptions")

            Button("Cancel") { dismiss() }
                .sheetSecondaryAction()
                .keyboardShortcut(.cancelAction)
                .axLeaf("YouTube.Button.Cancel")

            Button { submit(prefersExistingSubs: false) } label: {
                if matches.isEmpty {
                    Text("Transcribe")
                } else {
                    Text("Transcribe Again")
                }
            }
            .sheetPrimaryAction()
            .keyboardShortcut(hasLines ? nil : .defaultAction)
            .disabled(disabled || needsTools)
            .background { commandReturn }
            .axLeaf("YouTube.Button.Transcribe")
        }
    }

    /// ⌘⏎ transcribes however many lines the field has.
    private var commandReturn: some View {
        Button("Transcribe") { submit(prefersExistingSubs: false) }
            .keyboardShortcut(CommandReturn.shortcut)
            .disabled(disabled || needsTools)
            .opacity(0)
            .accessibilityHidden(true)
    }

    private var hasLines: Bool { draft.text.contains(where: \.isNewline) }

    /// In a list of links Return starts the next line; in a field with one line it transcribes.
    private func breakLine(_ press: KeyPress) -> KeyPress.Result {
        guard hasLines, press.modifiers.isDisjoint(with: [.command, .control]), fieldFocused, let editor = NSApp.keyWindow?.firstResponder as? NSTextView, !editor.hasMarkedText()
        else { return .ignored }
        editor.insertNewlineIgnoringFieldEditor(nil)
        return .handled
    }

    private var trimmed: String { draft.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var several: Bool { draft.videos.count > 1 }

    /// A text with no link in it stays enabled, so Transcribe can say what is wrong with it.
    private var disabled: Bool {
        if trimmed.isEmpty { return true }
        return !draft.list.links.isEmpty && (several ? draft.chosen : draft.videos).isEmpty
    }

    /// A link straight to an audio or video file downloads without yt-dlp, and has no captions to fetch.
    private var draftIsDirectMedia: Bool {
        !draft.list.links.isEmpty && draft.list.links.allSatisfy(\.isDirectMediaLink)
    }

    private var needsTools: Bool {
        !model.linkTools.ytDlpAvailable && !draftIsDirectMedia
    }

    /// What the library already made from the one link in the field.
    private var matches: [LibraryEntry] {
        draft.single.map(model.libraryEntries(madeFrom:)) ?? []
    }

    private func submit(prefersExistingSubs: Bool) {
        guard !disabled else { return }
        guard !several else {
            guard !prefersExistingSubs, !needsTools else { return }
            if draft.chosen.count > LinkDraft.asksAbove { asksAboutMany = true } else { queue() }
            return
        }
        let address = draft.single?.absoluteString ?? trimmed
        model.noteIntake(link: address, folder: model.windowIntakeFolder)
        if prefersExistingSubs {
            model.fetchYouTubeSubs(urlString: address)
        } else {
            model.transcribeYouTube(urlString: address)
        }
    }

    private func queue() {
        let links = draft.chosen
        let folder = model.windowIntakeFolder
        dismiss()
        model.linkQueue.add(links, into: folder)
    }
}

/// What the link sheet says about the links in its field.
@MainActor
enum LinkDraftCopy {
    static func lines(for draft: LinkDraft) -> [String] {
        var lines: [String] = []
        let count = draft.playlistLink == nil ? draft.videos.count : 0
        if count > 1 || (count == 1 && draft.list.links.count > 1) {
            var line = links(count)
            if let repeats = repeats(draft.list.repeats) { line += " · " + repeats }
            lines.append(line)
        }
        if !draft.list.links.isEmpty, let others = notLinks(draft.list.others) { lines.append(others) }
        if draft.hasPlaylistAmongLinks { lines.append(String(localized: "Paste a playlist on its own to choose its videos.")) }
        if draft.hasChannel { lines.append(String(localized: "Parola takes single videos and playlists, not a whole channel.")) }
        return lines
    }

    static func links(_ count: Int) -> String {
        count == 1 ? String(localized: "1 link") : String(localized: "\(count) links")
    }

    private static func repeats(_ count: Int) -> String? {
        switch count {
        case ..<1: nil
        case 1: String(localized: "1 duplicate skipped")
        default: String(localized: "\(count) duplicates skipped")
        }
    }

    static func notLinks(_ others: [String]) -> String? {
        guard let first = others.first else { return nil }
        let quoted = first.count > 40 ? String(first.prefix(39)) + "…" : first
        switch others.count {
        case 1: return String(localized: "“\(quoted)” isn't a link.")
        case 2: return String(localized: "“\(quoted)” and 1 more aren't links.")
        default: return String(localized: "“\(quoted)” and \(others.count - 1) more aren't links.")
        }
    }

    static func known(_ count: Int) -> String {
        count == 1
            ? String(localized: "1 of these is already in your library or the queue.")
            : String(localized: "\(count) of these are already in your library or the queue.")
    }
}
