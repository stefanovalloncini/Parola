import SwiftUI
import ParolaCore

/// A watched folder Parola can't reach stops the watch; the sidebar says so and offers to find it again.
struct UnavailableWatchedFolders: View {
    let store: WatchedFoldersStore

    var body: some View {
        let folders = store.unavailableFolders
        if !folders.isEmpty {
            Section("Watched Folders") {
                ForEach(folders) { folder in
                    UnavailableWatchedFolderRow(folder: folder) {
                        store.reattach(folder.id)
                    }
                }
                .axBranch("WatchedFolders")
            }
        }
    }
}

private struct UnavailableWatchedFolderRow: View {
    @Environment(AppModel.self) private var model
    let folder: WatchedFolder
    let locate: () -> Void

    var body: some View {
        Button(action: locate) {
            Label {
                Text(verbatim: folder.displayName)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } icon: {
                Image(systemName: "folder.badge.questionmark")
                    .foregroundStyle(DS.Palette.warning)
            }
        }
        .buttonStyle(.plain)
        .help("Unavailable. Click to locate it.")
        .contextMenu {
            Button("Locate…", action: locate)
            Button("Watched Folders Settings…") { model.openSettings(route: .watchedFolders) }
        }
        .axLeaf("Button.Locate")
    }
}
