import SwiftUI
import ParolaCore

/// Names the speaker of one line: in every turn of theirs, or in the turn the line is part of.
struct NameSpeakerSheet: View {
    let entryID: LibraryEntry.ID
    let transcript: Transcript
    let line: TranscriptSegment
    let speaker: String
    let onApply: (Transcript) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var onlyThisTurn = false
    @State private var recent: [String] = []
    @State private var isApplying = false
    @FocusState private var nameFocused: Bool
    private let hasOtherTurns: Bool
    private let others: [String]

    init(entryID: LibraryEntry.ID, transcript: Transcript, line: TranscriptSegment, speaker: String, onApply: @escaping (Transcript) -> Void) {
        self.entryID = entryID
        self.transcript = transcript
        self.line = line
        self.speaker = speaker
        self.onApply = onApply
        _name = State(initialValue: speaker)
        hasOtherTurns = SpeakerTurns(of: speaker, in: transcript.segments, chapters: []).count > 1
        others = transcript.uniqueSpeakers.filter { $0 != speaker }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: DS.Spacing.regular) {
                        SpeakerBadge(name: name, color: DS.speakerColor(for: speaker, slots: DS.speakerSlots(labels: transcript.uniqueSpeakers)))
                        TextField("Name", text: $name)
                            .focused($nameFocused)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.words)
                            .submitLabel(.done)
                            .onSubmit { apply() }
                    }
                    if hasOtherTurns {
                        Picker("Turns to change", selection: $onlyThisTurn) {
                            Text("All turns").tag(false)
                            Text("This turn only").tag(true)
                        }
                        .pickerStyle(.segmented)
                    }
                }
                if !others.isEmpty {
                    Section("Speakers in this transcript") {
                        NameChips(names: others) { name = $0 }
                    }
                }
                if !recent.isEmpty {
                    Section("Recent") {
                        NameChips(names: recent) { name = $0 }
                    }
                }
            }
            .tint(DS.Color.accentFill)
            .navigationTitle("Rename Speaker")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Apply", role: .confirm) { apply() }
                        .disabled(!canApply)
                }
            }
        }
        .task {
            let labels = Set(transcript.uniqueSpeakers)
            recent = await model.peopleStore.suggestions(limit: 8).map(\.name).filter { !labels.contains($0) }
        }
    }

    private var canApply: Bool {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !isApplying && !typed.isEmpty && typed != speaker
    }

    private func apply() {
        guard canApply else { return }
        isApplying = true
        let turnOnly = onlyThisTurn
        Task {
            onApply(turnOnly
                ? await model.nameTurn(at: line, name, on: transcript, entryID: entryID)
                : await model.applySpeakerRenames([speaker: name], on: transcript, entryID: entryID))
            dismiss()
        }
    }
}
