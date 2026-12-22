import SwiftUI
import ParolaCore

struct SpeakersSheet: View {
    let transcript: Transcript
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var drafts = SpeakerNameDrafts()
    @State private var spokenSeconds: [String: Double] = [:]
    @State private var firstLines: [String: TranscriptSegment] = [:]
    @State private var suggestions: [Person] = []
    @State private var searchText: String = ""
    @FocusState private var focusedSpeaker: String?

    var body: some View {
        SheetFrame(
            title: "Speakers",
            onClose: { dismiss() },
            content: { contentBody },
            footer: { footerBody }
        )
        .footerHasCancel()
        .onChange(of: transcript.segments, initial: true) { _, segments in
            spokenSeconds = Dictionary(uniqueKeysWithValues: SpeakerStats.compute(for: transcript).map { ($0.speaker, $0.durationSeconds) })
            firstLines = SpeakerFirstLine.lines(in: segments)
        }
        .onDisappear { model.playback.stopLine() }
        .task {
            suggestions = await model.peopleController.peopleStore.suggestions(limit: 8)
        }
    }

    private var contentBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.medium) {
                if !transcript.uniqueSpeakers.isEmpty {
                    SearchPill(text: $searchText, placeholder: "Search speakers…", leaf: "Speakers.TextField.Search")
                }
                if transcript.uniqueSpeakers.isEmpty {
                    Text("This transcript has no speakers. Choose Transcript ▸ Detect Speakers Again to find them.")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if filteredSpeakers.isEmpty && !transcript.uniqueSpeakers.isEmpty {
                    Text("No speakers match")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                }
                let speakers = transcript.uniqueSpeakers
                ForEach(filteredSpeakers, id: \.self) { speaker in
                    speakerRow(speaker, among: speakers)
                }
                if Self.offersSuggestions(hasSpeakers: !transcript.uniqueSpeakers.isEmpty, hasSuggestions: !filteredSuggestions.isEmpty) {
                    Divider().padding(.vertical, DS.Spacing.hair)
                    Text("Recent")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                    FlowChips(items: filteredSuggestions.map(\.name)) { name in
                        applySuggestion(name)
                    }
                }
            }
            .padding(DS.Spacing.regular)
        }
    }

    private var filteredSpeakers: [String] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return transcript.uniqueSpeakers }
        return transcript.uniqueSpeakers.filter { speaker in
            speaker.localizedCaseInsensitiveContains(query) ||
            drafts.name(of: speaker).localizedCaseInsensitiveContains(query)
        }
    }

    private var filteredSuggestions: [Person] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return suggestions }
        return suggestions.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var footerBody: some View {
        HStack(spacing: DS.Spacing.small) {
            Spacer()

            Button("Cancel") { dismiss() }
                .sheetSecondaryAction()
                .keyboardShortcut(.cancelAction)
                .axLeaf("Speakers.Button.Cancel")

            Button("Done") {
                model.peopleController.applySpeakerRenames(drafts.renames, merging: drafts.merged)
                dismiss()
            }
            .sheetPrimaryAction()
            .keyboardShortcut(.defaultAction)
            .axLeaf("Speakers.Button.Done")
        }
    }

    @ViewBuilder
    private func speakerRow(_ speaker: String, among speakers: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: DS.Spacing.small) {
                Text(speaker)
                    .font(DS.Font.bodyStrong)
                    .foregroundStyle(DS.Color.secondaryText)
                    .lineLimit(1)
                if let seconds = spokenSeconds[speaker] {
                    Text(verbatim: Timecode.format(seconds.rounded()))
                        .font(DS.Font.secondaryDigits)
                        .foregroundStyle(DS.Color.secondaryText)
                        .help("Speaking time")
                        .accessibilityLabel("Speaking time")
                        .accessibilityValue(Text(verbatim: Timecode.format(seconds.rounded())))
                }
                Spacer(minLength: DS.Spacing.small)
                if !drafts.merged.contains(speaker) { mergeMenu(speaker, among: speakers) }
                if let line = firstLines[speaker], model.player != nil {
                    FirstLineButton(label: speaker, line: line, leaf: "Speakers.Button.PlayFirstLine")
                }
            }
            .frame(minHeight: GlyphButtonStyle.defaultSide)
            if drafts.merged.contains(speaker) {
                mergedLine(speaker)
            } else {
                TextField("Rename", text: renameBinding(for: speaker))
                    .textFieldStyle(.plain)
                    .focused($focusedSpeaker, equals: speaker)
                    .fieldChrome(focused: focusedSpeaker == speaker)
                    .axLeaf("Speakers.TextField.Rename")
            }
        }
    }

    @ViewBuilder
    private func mergeMenu(_ speaker: String, among speakers: [String]) -> some View {
        let others = speakers.filter { $0 != speaker && !drafts.merged.contains($0) }
        if !others.isEmpty {
            Menu {
                ForEach(others, id: \.self) { other in
                    Button(drafts.outcome(of: other).name) {
                        if focusedSpeaker == speaker { focusedSpeaker = nil }
                        drafts.merge(speaker, into: other)
                    }
                    .axLeaf("Speakers.MenuItem.MergeInto.\(other)")
                }
            } label: {
                Text("Merge Into…")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.accentInk)
            }
            .menuStyle(.button)
            .buttonStyle(.quiet)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Merge \(speaker) into…")
            .accessibilityLabel(Text("Merge \(speaker) into…"))
            .axLeaf("Speakers.Menu.MergeInto")
        }
    }

    private func mergedLine(_ speaker: String) -> some View {
        HStack(spacing: DS.Spacing.regular) {
            Text("Will merge into \(drafts.outcome(of: speaker).name)")
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .lineLimit(1)
            Button { drafts.keepSeparate(speaker) } label: {
                Text("Keep Separate")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.accentInk)
            }
            .buttonStyle(.quiet)
            .fixedSize()
            .help("Keep \(speaker) separate")
            .accessibilityLabel(Text("Keep \(speaker) separate"))
            .axLeaf("Speakers.Button.KeepSeparate")
        }
        .frame(minHeight: 28)
    }

    private func renameBinding(for speaker: String) -> Binding<String> {
        Binding(
            get: { drafts.name(of: speaker) },
            set: { drafts.rename(speaker, to: $0) }
        )
    }

    private var activeFieldKey: String? {
        if let focused = focusedSpeaker { return focused }
        return drafts.typed.keys.first { !drafts.merged.contains($0) && drafts.name(of: $0) != $0 }
    }

    private func applySuggestion(_ name: String) {
        let target = activeFieldKey ?? transcript.uniqueSpeakers.first { !drafts.merged.contains($0) }
        guard let target else { return }
        drafts.rename(target, to: name)
        focusedSpeaker = target
    }

    static func offersSuggestions(hasSpeakers: Bool, hasSuggestions: Bool) -> Bool {
        hasSpeakers && hasSuggestions
    }
}

private struct FlowChips: View {
    let items: [String]
    let onTap: (String) -> Void

    var body: some View {
        LeadingFlow(spacing: DS.Spacing.tight) {
            ForEach(items, id: \.self) { item in
                Button(item) { onTap(item) }
                    .sheetButton()
                    .axLeaf("Speakers.Button.Suggestion")
            }
        }
    }
}
