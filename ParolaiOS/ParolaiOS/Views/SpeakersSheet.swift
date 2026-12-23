import SwiftUI
import ParolaCore

struct SpeakersSheet: View {
    let entryID: LibraryEntry.ID
    let transcript: Transcript
    let onApply: (Transcript) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var drafts = SpeakerNameDrafts()
    @State private var spokenSeconds: [String: Double] = [:]
    @State private var suggestions: [Person] = []
    @State private var isApplying: Bool = false
    @FocusState private var focused: String?

    static let noSpeakersHint = String(localized: "This transcript has no speakers.")

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if transcript.uniqueSpeakers.isEmpty {
                        Text(Self.noSpeakersHint)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(transcript.uniqueSpeakers, id: \.self) { speaker in
                            speakerRow(speaker)
                        }
                    }
                } header: {
                    Text("Speakers in this transcript")
                } footer: {
                    if !transcript.uniqueSpeakers.isEmpty { Text("Tap a name to change it.") }
                }
                if !suggestions.isEmpty, focused != nil {
                    Section {
                        NameChips(names: suggestions.map(\.name), pick: applySuggestion)
                    } header: {
                        Text("Recent")
                    }
                }
            }
            .tint(DS.Color.accentFill)
            .navigationTitle("Speakers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Apply", role: .confirm) { apply() }
                        .disabled(isApplying || drafts.renames.isEmpty)
                }
            }
        }
        .task {
            spokenSeconds = Dictionary(uniqueKeysWithValues: SpeakerStats.compute(for: transcript).map { ($0.speaker, $0.durationSeconds) })
            suggestions = await model.peopleStore.suggestions(limit: 8)
        }
    }

    private func speakerRow(_ speaker: String) -> some View {
        let outcome = drafts.outcome(of: speaker)
        let isMerged = drafts.merged.contains(speaker)
        return HStack(spacing: DS.Spacing.regular) {
            SpeakerBadge(name: outcome.name, color: DS.speakerColor(for: outcome.speaker, slots: DS.speakerSlots(labels: transcript.uniqueSpeakers)))
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                if isMerged {
                    Text(speaker)
                    Text("Will merge into \(outcome.name)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    TextField("Name", text: Binding(get: { drafts.name(of: speaker) }, set: { drafts.rename(speaker, to: $0) }))
                        .font(.body)
                        .focused($focused, equals: speaker)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.words)
                    details(of: speaker)
                }
            }
            Spacer(minLength: 0)
            if isMerged {
                Button("Keep Separate") { drafts.keepSeparate(speaker) }
                    .font(.subheadline)
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text("Keep \(speaker) separate"))
            } else {
                mergeMenu(speaker)
            }
        }
        .listRowBackground(focused == speaker ? DS.Color.selectionWash : nil)
    }

    /// The label a new name replaces, and how long the speaker talks.
    private func details(of speaker: String) -> some View {
        HStack(spacing: DS.Spacing.small) {
            if drafts.name(of: speaker) != speaker { Text(speaker) }
            if let seconds = spokenSeconds[speaker] {
                Text(verbatim: ClockTime.string(seconds.rounded()))
                    .monospacedDigit()
                    .accessibilityLabel(Text("Speaking time"))
                    .accessibilityValue(Text(verbatim: ClockTime.string(seconds.rounded())))
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func mergeMenu(_ speaker: String) -> some View {
        let others = transcript.uniqueSpeakers.filter { $0 != speaker && !drafts.merged.contains($0) }
        if !others.isEmpty {
            Menu {
                Section("Merge Into…") {
                    ForEach(others, id: \.self) { other in
                        Button(drafts.outcome(of: other).name) {
                            if focused == speaker { focused = nil }
                            drafts.merge(speaker, into: other)
                        }
                    }
                }
            } label: {
                Image(systemName: "arrow.triangle.merge")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .hoverEffect(.highlight)
            .accessibilityLabel(Text("Merge \(speaker) into…"))
        }
    }

    private func applySuggestion(_ name: String) {
        guard let focused else { return }
        drafts.rename(focused, to: name)
    }

    private func apply() {
        isApplying = true
        Task {
            let updated = await model.applySpeakerRenames(drafts.renames, on: transcript, entryID: entryID)
            onApply(updated)
            dismiss()
        }
    }
}

struct SpeakerBadge: View {
    let name: String
    let color: Color

    var body: some View {
        Circle()
            .fill(color.opacity(0.18))
            .frame(width: 28, height: 28)
            .overlay {
                Text(Self.initials(of: name))
                    .font(.footnote.weight(.semibold))
                    .dynamicTypeSize(...DynamicTypeSize.large)
                    .foregroundStyle(color)
            }
            .accessibilityHidden(true)
    }

    static func initials(of name: String) -> String {
        let letters = name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)
        return String(letters).uppercased()
    }
}

/// Names to tap instead of typing one, as a form's section shows them.
struct NameChips: View {
    let names: [String]
    let pick: (String) -> Void

    var body: some View {
        FlowLayout(spacing: DS.Spacing.small) {
            ForEach(names, id: \.self) { name in
                FilterChip(title: name, isSelected: false) { pick(name) }
            }
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
    }
}
