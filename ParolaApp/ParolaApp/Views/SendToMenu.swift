import SwiftUI
import ParolaCore

/// The "Send to" submenu, shared by the Transcript menu and the library row's context menu.
/// The model is a parameter, not an environment read: a `CommandMenu` sits outside the window's
/// environment and an `@Environment` read there traps at launch.
struct SendToMenu: View {
    let model: AppModel
    let entryIDs: [LibraryEntry.ID]
    /// Menus whose rows carry icons pass one; the menu bar's don't.
    var symbol: String?

    init(model: AppModel, entryID: LibraryEntry.ID?, symbol: String? = nil) {
        self.init(model: model, entryIDs: entryID.map { [$0] } ?? [], symbol: symbol)
    }

    init(model: AppModel, entryIDs: [LibraryEntry.ID], symbol: String? = nil) {
        self.model = model
        self.entryIDs = entryIDs
        self.symbol = symbol
    }

    var body: some View {
        Menu {
            SendToItems(model: model, entryIDs: entryIDs)
        } label: {
            if let symbol {
                Label("Send to", systemImage: symbol)
            } else {
                Text("Send to")
            }
        }
        .axLeaf("Menu.SendTo")
    }
}

/// The destinations Send to lists, or the way to set one up.
struct SendToItems: View {
    let model: AppModel
    let entryIDs: [LibraryEntry.ID]

    var body: some View {
        Group {
            if model.delivery.sendableDestinations.isEmpty {
                Button(String(localized: "Set Up Destinations…")) {
                    model.openSettings(route: .sendTo)
                }
                .accessibilityIdentifier("SendTo.MenuItem.SetUp")
                .axLeaf("SendTo.MenuItem.SetUp")
            } else {
                ForEach(model.delivery.sendableDestinations, id: \.id) { destination in
                    Button {
                        let ids = entryIDs
                        Task { await model.sendEntries(ids, to: destination.id) }
                    } label: {
                        Text(verbatim: destination.name)
                    }
                    .disabled(entryIDs.isEmpty)
                    .accessibilityIdentifier("SendTo.MenuItem.\(destination.id.uuidString)")
                    .axLeaf("SendTo.MenuItem.\(destination.id.uuidString)")
                }
            }
        }
    }
}
