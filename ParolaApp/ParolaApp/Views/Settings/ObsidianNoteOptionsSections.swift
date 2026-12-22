import SwiftUI
import ParolaCore

/// The frontmatter and note-body switches both Obsidian destinations share.
struct ObsidianNoteOptionsSections: View {
    @Binding var frontmatter: ObsidianFrontmatterOptions
    @Binding var noteBody: ObsidianBodyOptions
    @Binding var wikilinks: Bool

    var body: some View {
        Group {
            frontmatterSection
            bodySection
        }
    }

    private var frontmatterSection: some View {
        SettingsSection("Frontmatter") {
            toggleRow("Title", isOn: $frontmatter.title, leaf: "Title")
            toggleRow("Date", isOn: $frontmatter.date, leaf: "Date")
            toggleRow("Duration", isOn: $frontmatter.duration, leaf: "Duration")
            toggleRow("Source", isOn: $frontmatter.source, leaf: "Source")
            toggleRow("Language", isOn: $frontmatter.language, leaf: "Language")
            toggleRow("Model", isOn: $frontmatter.model, leaf: "Model")
            toggleRow("Speakers", isOn: $frontmatter.speakers, leaf: "FrontmatterSpeakers")
            toggleRow("Tags", isOn: $frontmatter.tags, leaf: "Tags")
            toggleRow("Summary", isOn: $frontmatter.summary, leaf: "FrontmatterSummary")
        }
    }

    private var bodySection: some View {
        SettingsSection("Note body") {
            NoteBodyToggles(noteBody: $noteBody)
            SettingRow("Link speaker names", description: "Writes a speaker as [[Name]] so Obsidian links the note to a person.") {
                Toggle("", isOn: $wikilinks)
                    .labelsHidden()
                    .axLeaf("SendTo.Toggle.Wikilinks")
            }
        }
    }

    private func toggleRow(_ title: LocalizedStringKey, isOn: Binding<Bool>, leaf: String) -> some View {
        SendToToggleRow(title, isOn: isOn, leaf: leaf)
    }
}

/// The switches for what a note's body carries, shared by every destination that writes a note.
struct NoteBodyToggles: View {
    @Binding var noteBody: ObsidianBodyOptions

    var body: some View {
        Group {
            SendToToggleRow("Summary", isOn: $noteBody.summary, leaf: "BodySummary")
            SendNotesRow(isOn: $noteBody.notes)
            SendToToggleRow("Transcript", isOn: $noteBody.transcript, leaf: "BodyTranscript")
            SendToToggleRow("Timestamps", isOn: $noteBody.timestamps, leaf: "BodyTimestamps")
            SendToToggleRow("Speaker names", isOn: $noteBody.speakers, leaf: "BodySpeakers")
            SendToToggleRow("Favorites", isOn: $noteBody.favorites, leaf: "BodyFavorites")
        }
    }
}

/// The switch every destination has for the lines written about the recording.
struct SendNotesRow: View {
    @Binding var isOn: Bool

    var body: some View {
        SettingRow("Notes", description: "What you wrote in the notepad. Off leaves it out of what is sent.") {
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .axLeaf("SendTo.Toggle.Notes")
        }
    }
}

private struct SendToToggleRow: View {
    let title: LocalizedStringKey
    @Binding var isOn: Bool
    let leaf: String

    init(_ title: LocalizedStringKey, isOn: Binding<Bool>, leaf: String) {
        self.title = title
        _isOn = isOn
        self.leaf = leaf
    }

    var body: some View {
        SettingRow(title) {
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .axLeaf("SendTo.Toggle.\(leaf)")
        }
    }
}
