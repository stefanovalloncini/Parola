import SwiftUI
import ParolaCore

/// A notepad: each line with the moment it was begun in the margin, and a blank one at the end to write in.
struct NoteLines<Now: View>: View {
    let notes: [TakeNote]
    /// A line's text as it stands, not as last drawn: a field that gives up the keyboard before the next draw writes back what it reads here.
    let newest: (TakeNote.ID) -> String?
    /// The blank line takes the keyboard as this turns on.
    let startsWriting: Bool
    /// A line's id, its text, and whether these are its first characters.
    let write: (TakeNote.ID, String, Bool) -> Void
    /// The keyboard left a line.
    let leave: () -> Void
    /// The lines took the keyboard, or gave it up.
    var keyboard: ((Bool) -> Void)?
    var play: ((Double) -> Void)?
    var delete: ((TakeNote.ID) -> Void)?
    /// The time a new line would get.
    @ViewBuilder let now: Now
    @FocusState private var focused: TakeNote.ID?
    @State private var blank = UUID()

    private struct Row: Identifiable {
        let id: TakeNote.ID
        var note: TakeNote?
    }

    private var rows: [Row] {
        let written = notes.map { Row(id: $0.id, note: $0) }
        return written.contains { $0.id == blank } ? written : written + [Row(id: blank)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            ForEach(rows) { row in
                NoteLine(note: row.note, play: play, delete: delete) {
                    field(row)
                } now: {
                    now
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: startsWriting) { if startsWriting { focused = blank } }
        .onChange(of: focused) { old, new in
            if old != nil, old != new { leave() }
            if (old == nil) != (new == nil) { keyboard?(new != nil) }
        }
        .onDisappear {
            leave()
            keyboard?(false)
        }
    }

    private func field(_ row: Row) -> some View {
        TextField("Note", text: text(of: row), prompt: row.note == nil ? Text("Type a note…") : nil, axis: .vertical)
            .textFieldStyle(.plain)
            .labelsHidden()
            .focused($focused, equals: row.id)
            .onSubmit { focused = blank }
            .onKeyPress(.escape) {
                focused = nil
                return .handled
            }
            .axLeaf("Notes.TextField.Line")
    }

    /// The blank line becomes a note with its first character and keeps its id, so the field under the caret stays the same one.
    private func text(of row: Row) -> Binding<String> {
        Binding(get: { newest(row.id) ?? "" }, set: { text in
            let isNew = row.id == blank
            write(row.id, text, isNew)
            if isNew, text.contains(where: { !$0.isWhitespace }) { blank = UUID() }
        })
    }
}

private struct NoteLine<Field: View, Now: View>: View {
    let note: TakeNote?
    let play: ((Double) -> Void)?
    let delete: ((TakeNote.ID) -> Void)?
    @ViewBuilder let field: Field
    @ViewBuilder let now: Now
    @Environment(AppModel.self) private var model
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.regular) {
            time
                .font(model.settings.monospacedTimestamps ? DS.Font.mono : DS.Font.secondaryDigits)
                .frame(minWidth: 44, alignment: .leading)
            field
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.primaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let note, let delete {
                Button { delete(note.id) } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(DS.Color.secondaryText)
                }
                .buttonStyle(.quiet)
                .opacity(hovering || model.voiceOverIsRunning ? 1 : 0)
                .help("Delete Note")
                .accessibilityLabel("Delete Note")
                .axLeaf("Notes.Button.Delete")
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    @ViewBuilder
    private var time: some View {
        if let note {
            let stamp = Timecode.format(note.time)
            if let play {
                Button { play(note.time) } label: { Text(verbatim: stamp) }
                    .buttonStyle(.quiet)
                    .foregroundStyle(DS.Color.accentInk)
                    .help("Play from Here")
                    .axLeaf("Notes.Button.Time")
            } else {
                Text(verbatim: stamp).foregroundStyle(DS.Color.accentInk)
            }
        } else {
            now
                .foregroundStyle(DS.Color.secondaryText)
                .accessibilityHidden(true)
        }
    }
}
