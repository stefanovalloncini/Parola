import SwiftUI
import ParolaCore

/// Picks who a speaker label stands for. The guests of the recording's calendar event come first, then every person in
/// the directory, most used first; the list narrows as a name is typed, and a name that isn't there yet can be added.
struct AssignSpeakerPopover: View {
    let label: String
    let onRenameLabel: () -> Void
    private var namesLiveTake = false
    private var liveTakeID: Int?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var newName: String = ""
    @FocusState private var nameFocused: Bool

    init(label: String, onRenameLabel: @escaping () -> Void) {
        self.label = label
        self.onRenameLabel = onRenameLabel
    }

    /// Names a speaker of the take recording now.
    init(liveLabel: String, takeID: Int) {
        label = liveLabel
        onRenameLabel = {}
        namesLiveTake = true
        liveTakeID = takeID
    }

    private var assigned: Person? { namesLiveTake ? model.livePerson(showing: label) : model.peopleController.person(forSpeaker: label) }

    private var guests: [SpeakerCandidate] {
        namesLiveTake ? model.liveSpeakerCandidates(inTake: liveTakeID) : model.selectedEntrySpeakerCandidates
    }

    private var choices: [SpeakerChoice] {
        AppModel.speakerChoices(guests: guests, people: model.peopleController.peopleByUse, typed: newName)
    }

    /// A typed name nobody offered matches: only the field is left, to make them.
    private var typedPastEveryone: Bool { choices.isEmpty && !(model.peopleController.people.isEmpty && guests.isEmpty) }

    private var labelColor: Color {
        namesLiveTake ? LiveTurns.colors(for: model.liveSegments, in: model)(label) : model.peopleController.speakerColor(for: label)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if !typedPastEveryone {
                if choices.isEmpty {
                    Text("No people yet — type a name below.")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .padding(.horizontal, DS.Spacing.regular)
                        .padding(.vertical, DS.Spacing.small)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(choices) { choice in
                                choiceRow(choice)
                            }
                        }
                        .padding(.vertical, DS.Spacing.tight)
                    }
                    .frame(maxHeight: 220)
                }
                Divider()
            }
            addField
            if !namesLiveTake {
                Divider()
                footer
            }
        }
        .frame(width: 280)
        .closesOnEscape()
        .onAppear { if namesLiveTake { nameFocused = true } }
    }

    /// The person whose name Parola gave this speaker by voice, while the user hasn't answered.
    private var voiceNamed: UUID? {
        guard !namesLiveTake, let assigned, model.openEntryVoiceNames[assigned.id] != nil else { return nil }
        return assigned.id
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            HStack(spacing: DS.Spacing.small) {
                Circle()
                    .fill(labelColor)
                    .frame(width: 8, height: 8)
                Text(verbatim: label)
                    .font(DS.Font.bodyStrong)
                    .lineLimit(1)
                    .accessibilityLabel(Text(verbatim: voiceNamed == nil ? label : "\(label), \(VoiceNameAnswers.spokenMark)"))
                Spacer(minLength: 0)
            }
            if let voiceNamed {
                VoiceNameMark(person: voiceNamed, leafPrefix: "Assign.Button") { dismiss() }
                    .padding(.leading, 8 + DS.Spacing.small)
            }
        }
        .padding(.horizontal, DS.Spacing.regular)
        .padding(.vertical, DS.Spacing.small)
    }

    private func choiceRow(_ choice: SpeakerChoice) -> some View {
        let isAssigned = choice.person != nil && choice.person?.id == assigned?.id
        return AssignRow(isSelected: isAssigned) {
            pick(choice)
            dismiss()
        } content: {
            PersonAvatar(
                name: choice.name, colorIndex: choice.person?.colorIndex ?? 0, side: 16,
                photo: choice.person.flatMap { model.peopleController.personPhotos[$0.id] }
            )
            Text(verbatim: choice.name)
                .font(DS.Font.body)
                .lineLimit(1)
            Spacer(minLength: DS.Spacing.small)
            if isAssigned {
                Image(systemName: "checkmark")
                    .font(DS.Font.caption)
            } else if choice.fromCalendar {
                Text("From the calendar")
                    .font(DS.Font.caption)
                    .opacity(0.7)
                    .lineLimit(1)
            } else if let person = choice.person {
                Text(verbatim: "\(model.peopleController.usageCount(of: person))")
                    .font(DS.Font.caption)
                    .opacity(0.7)
            }
        }
        .axLeaf("Assign.Button.Person.\(choice.name)")
    }

    private func pick(_ choice: SpeakerChoice) {
        if namesLiveTake {
            model.nameLiveSpeaker(label, to: choice, inTake: liveTakeID)
        } else if let person = choice.person {
            Task { await model.peopleController.assignSpeaker(label: label, to: person, email: choice.guest?.email) }
        } else {
            Task { await model.peopleController.assignSpeaker(label: label, toNewPersonNamed: choice.name, email: choice.guest?.email) }
        }
    }

    private var addField: some View {
        TextField("Add a speaker…", text: $newName)
            .textFieldStyle(.plain)
            .focused($nameFocused)
            .fieldChrome(focused: nameFocused)
            .onSubmit { commit() }
            .padding(.horizontal, DS.Spacing.regular)
            .padding(.vertical, DS.Spacing.small)
            .axLeaf("Assign.TextField.NewPerson")
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 0) {
            footerButton("Rename label…") {
                dismiss()
                onRenameLabel()
            }
            .axLeaf("Assign.Button.RenameLabel")
            footerButton("No Speaker") {
                Task { await model.peopleController.clearSpeaker(label: label) }
                dismiss()
            }
            .axLeaf("Assign.Button.ClearSpeaker")
        }
        .padding(.vertical, DS.Spacing.tight)
    }

    private func footerButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        AssignRow(isSelected: false, action: action) {
            Text(title)
                .font(DS.Font.body)
            Spacer(minLength: 0)
        }
    }

    private func commit() {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if namesLiveTake {
            model.nameLiveSpeaker(label, to: trimmed, inTake: liveTakeID)
        } else {
            Task { await model.peopleController.assignSpeaker(label: label, toNewPersonNamed: trimmed) }
        }
        newName = ""
        dismiss()
    }
}

/// A 28 pt popover row that hovers and fills like the model and language pickers' rows.
private struct AssignRow<Content: View>: View {
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Spacing.small) { content() }
                .padding(.horizontal, DS.Spacing.regular)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        }
        .buttonStyle(.plain)
        .rowChrome(
            selected: isSelected,
            hovered: hovering,
            radius: DS.Radius.small,
            selection: .prominent(fill: DS.Color.accentFill, foreground: DS.Color.onAccent)
        )
        .onHover { hovering = $0 }
        .padding(.horizontal, DS.Spacing.tight)
    }
}
