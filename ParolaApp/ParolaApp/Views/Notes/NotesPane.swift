import SwiftUI
import ParolaCore

/// The Notes tab: what was written while the recording ran, each line a click from its moment.
struct NotesPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.transcriptTextStep) private var textStep
    @State private var notes: EntryNotes
    @State private var startsWriting: Bool

    init(entryID: LibraryEntry.ID, model: AppModel) {
        let notes = EntryNotes(entryID: entryID, model: model)
        _notes = State(initialValue: notes)
        _startsWriting = State(initialValue: notes.lines.isEmpty)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TranscriptTitleHeading()
                NoteLines(
                    notes: notes.lines,
                    newest: { [notes] line in notes.lines.first { $0.id == line }?.text },
                    startsWriting: startsWriting,
                    write: { notes.write($0, text: $1, isNew: $2) },
                    leave: { notes.settle() },
                    play: model.playback.player == nil ? nil : { model.playback.seekAndPlay(seconds: $0) },
                    delete: { notes.delete($0) },
                    now: { PlayheadTime() }
                )
                .disabled(model.selectedEntryIsSwapping)
            }
            .readingColumnFrame(textStep)
            .padding(.bottom, DS.Spacing.large)
        }
        .headerBandSource()
        .background(DS.Palette.page)
        .headerBandPage()
        .onChange(of: model.selectedEntryIsSwapping) { _, swapping in if swapping { notes.settle() } }
        .onChange(of: stored) { _, stored in notes.adopt(stored) }
        .axBranch("Notes")
    }

    private var stored: [TakeNote] { model.libraryEntry(id: notes.entryID)?.takeNotes ?? [] }
}

/// Its own view, so a playing transcript redraws this time and not the lines.
private struct PlayheadTime: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text(verbatim: Timecode.format(model.playback.currentTime))
    }
}
