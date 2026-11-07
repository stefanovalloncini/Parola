import SwiftUI
import ParolaCore

/// View ▸ Go: every sidebar page, and Statistics, on ⌘1–7 in sidebar order; the transcript's panes take ⌥⌘1–3.
struct GoCommands: View {
    let model: AppModel

    var body: some View {
        Section("Go") {
            Button("Library") { model.goHome() }
                .keyboardShortcut("1", modifiers: [.command])
                .axLeaf("Menu.View.Go.Library")
            Button("Transcriptions") { model.browseCategory(.transcription) }
                .keyboardShortcut("2", modifiers: [.command])
                .axLeaf("Menu.View.Go.Transcriptions")
            if model.features.isEnabled(.meetings) {
                Button("Meetings") { model.browseCategory(.meeting) }
                    .keyboardShortcut("3", modifiers: [.command])
                    .axLeaf("Menu.View.Go.Meetings")
            }
            if model.features.isEnabled(.dictation) {
                Button("Dictations") { model.browseCategory(.dictation) }
                    .keyboardShortcut("4", modifiers: [.command])
                    .axLeaf("Menu.View.Go.Dictations")
            }
            Button("Queue") { model.openQueue() }
                .keyboardShortcut("5", modifiers: [.command])
                .disabled(!model.sidebarShowsActivity)
                .axLeaf("Menu.View.Go.Activity")
            Button("Recently Deleted") { model.openRecentlyDeleted() }
                .keyboardShortcut("6", modifiers: [.command])
                .axLeaf("Menu.View.Go.RecentlyDeleted")
            Button("Statistics") { model.openStatistics() }
                .keyboardShortcut("7", modifiers: [.command])
                .axLeaf("Menu.View.Statistics")
        }
        .disabled(model.introduction.isPresented)
    }
}
