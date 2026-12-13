import SwiftUI
import ParolaCore

/// The people assigned most often, each one a place of its own: the whole library narrowed to them.
struct PeopleSidebarSection: View {
    let people: [Person]
    @Environment(AppModel.self) private var model

    static let rowLimit = 5

    /// The section is for people who are already in use; an empty directory shows nothing at all.
    static func isVisible(showMostUsed: Bool, people: [Person]) -> Bool {
        showMostUsed && !people.isEmpty
    }

    var body: some View {
        Section("People") {
            ForEach(people) { person in
                Label {
                    Text(verbatim: person.name)
                } icon: {
                    SidebarPersonMark(person: person)
                }
                .badge(model.peopleController.transcriptCount(of: person))
                .tag(SidebarItem.person(person.id))
                .contextMenu { PersonRowMenu(model: model, person: person) }
                .axLeaf("Row.Person.\(person.name)")
            }
            if model.peopleController.people.count > people.count {
                Button { model.peopleController.showingPeopleSheet = true } label: {
                    Label { Text("All People…") } icon: { SidebarIcon("ellipsis.circle") }
                        .foregroundStyle(DS.Color.secondaryText)
                }
                .buttonStyle(.plain)
                .axLeaf("Row.AllPeople")
            }
        }
    }
}

/// A person's initials in the icon slot; on the row the list fills with the accent, it takes the light variant so its initials still read.
private struct SidebarPersonMark: View {
    let person: Person
    @Environment(AppModel.self) private var model
    @Environment(\.backgroundProminence) private var backgroundProminence

    var body: some View {
        SidebarIcon {
            PersonAvatar(
                name: person.name,
                colorIndex: person.colorIndex,
                side: DS.Library.avatarSidebar,
                form: backgroundProminence == .increased ? .header : .list,
                photo: model.peopleController.personPhotos[person.id]
            )
        }
    }
}

enum PeopleSheetRequest: Equatable {
    case rename(UUID)
    case delete(UUID)
}

/// A sidebar person's right-click: what can be done to them, then the whole directory.
struct PersonRowMenu: View {
    let model: AppModel
    let person: Person

    var body: some View {
        Group {
            Button("Show Transcripts", systemImage: "doc.text") { model.browsePerson(person.id) }
                .axLeaf("MenuItem.ShowTranscripts")
            Button("Rename…", systemImage: "pencil") { model.peopleController.managePerson(.rename(person.id)) }
                .axLeaf("MenuItem.Rename")
            Toggle("This Is Me", isOn: Binding(
                get: { person.isMe },
                set: { isMe in Task { await model.peopleController.setMePerson(isMe ? person.id : nil) } }
            ))
            .axLeaf("MenuItem.ThisIsMe")
            Divider()
            Button("Manage People…", systemImage: DS.Symbol.people) { model.peopleController.showingPeopleSheet = true }
                .axLeaf("MenuItem.ManagePeople")
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive) { model.peopleController.managePerson(.delete(person.id)) }
                .axLeaf("MenuItem.Delete")
        }
        .menuIcons()
    }
}
