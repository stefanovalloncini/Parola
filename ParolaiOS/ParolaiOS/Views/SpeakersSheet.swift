import SwiftUI
import ParolaCore

struct SpeakersSheet: View {
    let entryID: LibraryEntry.ID
    let transcript: Transcript
    let onApply: (Transcript) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var renames: [String: String] = [:]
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
                }
                if !suggestions.isEmpty, focused != nil {
                    Section {
                        FlowLayout(spacing: DS.Spacing.small) {
                            ForEach(suggestions.map(\.name), id: \.self) { name in
                                FilterChip(title: name, isSelected: false) { applySuggestion(name) }
                            }
                        }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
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
                        .disabled(isApplying || renames.isEmpty)
                }
            }
        }
        .task {
            suggestions = await model.peopleStore.suggestions(limit: 8)
        }
    }

    private func speakerRow(_ speaker: String) -> some View {
        let name = renames[speaker] ?? speaker
        let slots = DS.speakerSlots(labels: transcript.uniqueSpeakers)
        return HStack(spacing: DS.Spacing.regular) {
            Circle()
                .fill(DS.speakerColor(for: speaker, slots: slots).opacity(0.18))
                .frame(width: 28, height: 28)
                .overlay {
                    Text(Self.initials(of: name))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(DS.speakerColor(for: speaker, slots: slots))
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                TextField("Name", text: Binding(
                    get: { renames[speaker] ?? speaker },
                    set: { renames[speaker] = $0 }
                ))
                .font(.body)
                .focused($focused, equals: speaker)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.words)
                if name != speaker {
                    Text(speaker)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listRowBackground(focused == speaker ? DS.Color.selectionWash : Color.clear)
    }

    static func initials(of name: String) -> String {
        let letters = name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)
        return String(letters).uppercased()
    }

    private func applySuggestion(_ name: String) {
        guard let focused else { return }
        renames[focused] = name
    }

    private func apply() {
        isApplying = true
        Task {
            let updated = await model.applySpeakerRenames(renames, on: transcript, entryID: entryID)
            onApply(updated)
            dismiss()
        }
    }
}
