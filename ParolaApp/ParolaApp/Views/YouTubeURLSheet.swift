import SwiftUI
import ParolaCore

struct YouTubeURLSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var urlDraft: String = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        SheetFrame(
            title: "Transcribe Link",
            onClose: { dismiss() },
            content: { contentBody },
            footer: { footerBody }
        )
        .sheetDescription(Text("Paste a link from YouTube or another site, or a link straight to an audio or video file. Parola downloads the audio to this Mac."))
        .footerHasCancel()
        .onAppear {
            model.youtubeURLError = nil
            model.linkTools.refreshYtDlpAvailability()
            if let prefill = model.takeLinkSheetPrefill() {
                urlDraft = prefill.absoluteString
            }
            fieldFocused = true
        }
    }

    private var contentBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.regular) {
                TextField("https://www.youtube.com/watch?v=…", text: $urlDraft)
                    .textFieldStyle(.plain)
                    .focused($fieldFocused)
                    .fieldChrome(focused: fieldFocused)
                    .onSubmit { submit(prefersExistingSubs: false) }
                    .onChange(of: urlDraft) { _, _ in model.youtubeURLError = nil }
                    .axLeaf("YouTube.TextField.URL")

                if let error = model.youtubeURLError {
                    Text(error)
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.dangerText)
                        .fixedSize(horizontal: false, vertical: true)
                        .axLeaf("YouTube.Text.URLError")
                }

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

                if needsTools {
                    LinkToolsSetupCard()
                }
            }
            .padding(DS.Spacing.regular)
        }
    }

    private var footerBody: some View {
        HStack(spacing: DS.Spacing.small) {
            Spacer(minLength: DS.Spacing.small)

            Button("Use Captions") { submit(prefersExistingSubs: true) }
                .sheetSecondaryAction()
                .disabled(disabled || !model.linkTools.ytDlpAvailable || draftIsDirectMedia)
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
            .keyboardShortcut(.defaultAction)
            .disabled(disabled || needsTools)
            .axLeaf("YouTube.Button.Transcribe")
        }
    }

    private var disabled: Bool {
        urlDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A link straight to an audio or video file downloads without yt-dlp, and has no captions to fetch.
    private var draftIsDirectMedia: Bool {
        URL(string: urlDraft.trimmingCharacters(in: .whitespacesAndNewlines))?.isDirectMediaLink == true
    }

    private var needsTools: Bool {
        !model.linkTools.ytDlpAvailable && !draftIsDirectMedia
    }

    /// What the library already made from the address in the field.
    private var matches: [LibraryEntry] {
        guard let link = URL(string: urlDraft.trimmingCharacters(in: .whitespacesAndNewlines)), link.isWebLink else { return [] }
        return model.libraryEntries(madeFrom: link)
    }

    private func submit(prefersExistingSubs: Bool) {
        let trimmed = urlDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        model.noteIntake(link: trimmed, folder: model.windowIntakeFolder)
        if prefersExistingSubs {
            model.fetchYouTubeSubs(urlString: trimmed)
        } else {
            model.transcribeYouTube(urlString: trimmed)
        }
    }
}
