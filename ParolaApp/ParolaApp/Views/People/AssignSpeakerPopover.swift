import SwiftUI
import ParolaCore

/// Picks who a speaker label stands for. Every person in the directory is offered, most used
/// first, and a name that isn't there yet can be typed in.
struct AssignSpeakerPopover: View {
    let label: String
    let onRenameLabel: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var newName: String = ""
    @FocusState private var nameFocused: Bool

    private var assigned: Person? { model.person(forSpeaker: label) }

    private var people: [Person] { model.peopleByUse }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if people.isEmpty {
                Text("No people yet — type a name below.")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .padding(.horizontal, DS.Spacing.regular)
                    .padding(.vertical, DS.Spacing.small)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(people) { person in
                            personRow(person)
                        }
                    }
                    .padding(.vertical, DS.Spacing.tight)
                }
                .frame(maxHeight: 220)
            }
            Divider()
            addField
            Divider()
            footer
        }
        .frame(width: 280)
        .closesOnEscape()
    }

    private var header: some View {
        HStack(spacing: DS.Spacing.small) {
            Circle()
                .fill(model.speakerColor(for: label))
                .frame(width: 8, height: 8)
            Text(verbatim: label)
                .font(DS.Font.bodyStrong)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Spacing.regular)
        .padding(.vertical, DS.Spacing.small)
    }

    private func personRow(_ person: Person) -> some View {
        let isAssigned = person.id == assigned?.id
        return AssignRow(isSelected: isAssigned) {
            Task { await model.assignSpeaker(label: label, to: person) }
            dismiss()
        } content: {
            PersonAvatar(name: person.name, colorIndex: person.colorIndex, side: 16)
            Text(verbatim: person.name)
                .font(DS.Font.body)
                .lineLimit(1)
            Spacer(minLength: DS.Spacing.small)
            if isAssigned {
                Image(systemName: "checkmark")
                    .font(DS.Font.caption)
            } else {
                Text(verbatim: "\(model.usageCount(of: person))")
                    .font(DS.Font.caption)
                    .opacity(0.7)
            }
        }
        .axLeaf("Assign.Button.Person.\(person.name)")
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
                Task { await model.clearSpeaker(label: label) }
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
        Task { await model.assignSpeaker(label: label, toNewPersonNamed: trimmed) }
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
