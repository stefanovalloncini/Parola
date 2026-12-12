import SwiftUI
import ParolaCore

struct ManagePeopleSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetFrame(
            title: "Manage People",
            onClose: { dismiss() },
            content: {
                ScrollView {
                    PeopleDirectoryList(takesRequests: true)
                        .padding(DS.Spacing.regular)
                }
            },
            footer: {
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }
                        .sheetPrimaryAction()
                        .keyboardShortcut(.defaultAction)
                        .axLeaf("People.Button.Done")
                }
            }
        )
        .sheetSize(width: 480, minHeight: 300)
    }
}

/// The directory itself: add, rename, merge and delete. Shown in the sheet and in the People pane.
struct PeopleDirectoryList: View {
    /// Only the sheet asks what a sidebar person's menu wanted; the People pane in Settings leaves it.
    var takesRequests = false
    /// In a grouped form each person is a row of the form's own box, not a card inside it.
    var inForm = false
    @Environment(AppModel.self) private var model
    @State private var newName: String = ""
    @FocusState private var addFocused: Bool
    @State private var renaming: Person?
    @State private var renameDraft: String = ""
    @State private var deleting: Person?
    @State private var merging: MergePair?
    @State private var photoDropTarget: UUID?

    /// Who is folded into whom, while the confirmation is up.
    private struct MergePair: Identifiable {
        let source: Person
        let target: Person
        var id: UUID { source.id }
    }

    private var people: [Person] { model.peopleController.peopleByUse }

    var body: some View {
        if inForm {
            formRows
        } else {
            stack
        }
    }

    @ViewBuilder private var formRows: some View {
        if people.isEmpty {
            InlineEmptyText("No people yet")
        } else {
            ForEach(people) { person in
                row(person)
            }
        }
        // The alerts hang off the one row that is always there.
        withAlerts(addRow)
    }

    private var stack: some View {
        withAlerts(
            VStack(alignment: .leading, spacing: DS.Spacing.small) {
                if people.isEmpty {
                    InlineEmptyText("No people yet")
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(people.enumerated()), id: \.element.id) { position, person in
                            if position > 0 { Divider() }
                            row(person)
                                .padding(.horizontal, DS.Spacing.medium)
                                .padding(.vertical, DS.Spacing.small)
                        }
                    }
                    .cardBackground()
                }
                addRow
            }
            .onAppear { if takesRequests { takeRequest() } }
        )
    }

    private func withAlerts(_ content: some View) -> some View {
        content
        .alert("Rename person", isPresented: isRenaming, presenting: renaming) { person in
            TextField("Name", text: $renameDraft)
            Button("Cancel", role: .cancel) { renaming = nil }
                .axLeaf("People.Button.RenameCancel")
            Button("Rename") { commitRename(of: person) }
                .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .axLeaf("People.Button.RenameConfirm")
        } message: { _ in
            if inForm {
                Text("The new name replaces the old one in every transcript.")
            } else {
                Text("The new name replaces the old one in every transcript. ⌘Z puts the old name back.")
            }
        }
        .alert("Merge people", isPresented: isMerging, presenting: merging) { pair in
            Button("Cancel", role: .cancel) { merging = nil }
                .axLeaf("People.Button.MergeCancel")
            Button("Merge") {
                Task { await model.peopleController.mergePerson(pair.source.id, into: pair.target.id) }
                merging = nil
            }
            .axLeaf("People.Button.MergeConfirm")
        } message: { pair in
            Text("\(pair.source.name) is folded into \(pair.target.name), and the transcripts that named them take the new name. That rewrite can't be undone.")
        }
        .alert("Delete person", isPresented: isDeleting, presenting: deleting) { person in
            Button("Cancel", role: .cancel) { deleting = nil }
                .axLeaf("People.Button.DeleteCancel")
            Button("Delete", role: .destructive) {
                Task { await model.peopleController.deletePerson(person.id) }
                deleting = nil
            }
            .axLeaf("People.Button.DeleteConfirm")
        } message: { person in
            if inForm {
                Text("\(person.name) is forgotten and the transcripts stop pointing at them. The names already written into them stay.")
            } else {
                Text("\(person.name) is forgotten and the transcripts stop pointing at them. The names already written into them stay. ⌘Z brings them back.")
            }
        }
    }

    private func row(_ person: Person) -> some View {
        HStack(spacing: DS.Spacing.small) {
            PersonAvatar(name: person.name, colorIndex: person.colorIndex, side: 22, photo: model.peopleController.personPhotos[person.id])
                .overlay {
                    if photoDropTarget == person.id {
                        Circle().strokeBorder(DS.Color.accent, lineWidth: 2)
                    }
                }
            Text(verbatim: person.name)
                .font(DS.Font.body)
                .lineLimit(1)
            if model.peopleWithVoice.contains(person.id) {
                Image(systemName: VoiceNameAnswers.symbol)
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.secondaryText)
                    .help("Parola knows this voice")
                    .accessibilityLabel("Parola knows this voice")
                    .axLeaf("People.Image.Voice.\(person.name)")
            }
            Spacer(minLength: DS.Spacing.small)
            Text(verbatim: SegmentCount.assignments(model.peopleController.usageCount(of: person)))
                .font(DS.Font.caption)
                .monospacedDigit()
                .foregroundStyle(DS.Color.secondaryText)
            Menu {
                Button("Rename…") {
                    renameDraft = person.name
                    renaming = person
                }
                .axLeaf("People.MenuItem.Rename.\(person.name)")
                PersonPhotoMenuItems(person: person)
                MergeIntoMenu(person: person, people: people) { target in
                    merging = MergePair(source: person, target: target)
                }
                .equatable()
                Toggle("This Is Me", isOn: isMe(person))
                    .axLeaf("People.MenuItem.ThisIsMe.\(person.name)")
                PersonVoiceMenuItems(person: person)
                Divider()
                Button("Delete", role: .destructive) { deleting = person }
                    .axLeaf("People.MenuItem.Delete.\(person.name)")
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
            .accessibilityLabel("More")
            .axLeaf("People.Menu.Row.\(person.name)")
        }
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            model.peopleController.dropPersonPhoto(urls, for: person.id)
        } isTargeted: { targeted in
            if targeted {
                photoDropTarget = person.id
            } else if photoDropTarget == person.id {
                photoDropTarget = nil
            }
        }
    }

    private var addRow: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.hair) {
            HStack(spacing: DS.Spacing.small) {
                addField
                    .onSubmit { add() }
                    .axLeaf("People.TextField.Add")
                Button("Add") { add() }
                    .sheetButton()
                    .disabled(draftIsEmpty || draftIsKnown)
                    .axLeaf("People.Button.Add")
            }
            if draftIsKnown {
                Text("Already in People")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
            }
        }
    }

    private var draftIsEmpty: Bool { newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var draftIsKnown: Bool { !draftIsEmpty && model.peopleController.person(named: newName) != nil }

    @ViewBuilder private var addField: some View {
        if inForm {
            TextField("Add a person…", text: $newName, prompt: Text("Add a person…"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
        } else {
            TextField("Add a person…", text: $newName)
                .textFieldStyle(.plain)
                .focused($addFocused)
                .fieldChrome(focused: addFocused)
        }
    }

    /// A rename onto a name the directory already holds folds the two people together, so it asks
    /// with the Merge wording instead of promising a plain rename.
    private func commitRename(of person: Person) {
        let draft = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        renaming = nil
        guard !draft.isEmpty else { return }
        if let existing = model.peopleController.person(named: draft), existing.id != person.id {
            // Next turn: a second alert raised while the first is still dismissing is dropped.
            Task { @MainActor in merging = MergePair(source: person, target: existing) }
            return
        }
        Task { await model.peopleController.renamePerson(person.id, to: draft) }
    }

    private func takeRequest() {
        guard let request = model.peopleController.peopleSheetRequest else { return }
        model.peopleController.peopleSheetRequest = nil
        switch request {
        case .rename(let id):
            guard let person = model.peopleController.person(id: id) else { return }
            renameDraft = person.name
            renaming = person
        case .delete(let id):
            deleting = model.peopleController.person(id: id)
        }
    }

    private func add() {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !draftIsKnown else { return }
        Task { await model.peopleController.addPerson(named: trimmed) }
        newName = ""
    }

    private var isRenaming: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var isMerging: Binding<Bool> {
        Binding(get: { merging != nil }, set: { if !$0 { merging = nil } })
    }

    /// Your side of a meeting takes this person's name.
    private func isMe(_ person: Person) -> Binding<Bool> {
        Binding(get: { person.isMe }, set: { isMe in Task { await model.peopleController.setMePerson(isMe ? person.id : nil) } })
    }

    private var isDeleting: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }
}

/// Choose Photo… and, once the person has one, Remove Photo.
struct PersonPhotoMenuItems: View {
    let person: Person
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("Choose Photo…") { Task { await model.peopleController.choosePersonPhoto(for: person.id) } }
            .axLeaf("People.MenuItem.ChoosePhoto.\(person.name)")
        if model.peopleController.personPhotos[person.id] != nil {
            Button("Remove Photo") { Task { await model.peopleController.removePersonPhoto(for: person.id) } }
                .axLeaf("People.MenuItem.RemovePhoto.\(person.name)")
        }
    }
}

/// Recognize by Voice and Forget This Voice, for a person with a voice or with recognition turned off.
struct PersonVoiceMenuItems: View {
    let person: Person
    @Environment(AppModel.self) private var model

    var body: some View {
        let hasVoice = model.peopleWithVoice.contains(person.id)
        let recognized = !model.peopleNotRecognized.contains(person.id)
        if hasVoice || !recognized {
            Divider()
            Toggle("Recognize by Voice", isOn: Binding(
                get: { recognized },
                set: { isOn in Task { await model.setVoiceRecognition(isOn, for: person.id) } }
            ))
            .axLeaf("People.MenuItem.RecognizeByVoice.\(person.name)")
            if hasVoice {
                Button("Forget This Voice") { Task { await model.forgetVoice(of: person.id) } }
                    .axLeaf("People.MenuItem.ForgetVoice.\(person.name)")
            }
        }
    }
}

private struct MergeIntoMenu: View, Equatable {
    let person: Person
    let people: [Person]
    let merge: (Person) -> Void

    nonisolated static func == (lhs: MergeIntoMenu, rhs: MergeIntoMenu) -> Bool {
        lhs.person == rhs.person && lhs.people == rhs.people
    }

    var body: some View {
        Menu("Merge Into") {
            ForEach(people.filter { $0.id != person.id }) { target in
                Button(target.name) { merge(target) }
                    .axLeaf("People.MenuItem.MergeInto.\(target.name)")
            }
        }
        .disabled(people.count < 2)
    }
}
