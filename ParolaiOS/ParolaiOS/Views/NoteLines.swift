import SwiftUI
import ParolaCore

/// A notepad: each line with the moment it was begun, and a blank one at the end to write in.
struct NoteLines: View {
    let draft: NotesDraft
    @FocusState.Binding var focused: TakeNote.ID?
    /// The blank line takes the keyboard each time this changes to anything but zero.
    var writeRequest = 0
    /// Nil where there is nothing to play, and a time is then only read.
    var play: ((Double) -> Void)?
    var showsDelete = false
    @State private var blank = UUID()
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .subheadline) private var timeWidth: CGFloat = 48

    private struct Row: Identifiable {
        let id: TakeNote.ID
        var note: TakeNote?
    }

    private var rows: [Row] {
        draft.pad.lines.filter { $0.id != blank }.map { Row(id: $0.id, note: $0) } + [Row(id: blank)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: typeSize.isAccessibilitySize ? DS.Spacing.regular : 0) {
            ForEach(rows) { row in
                line(row)
                    .onChange(of: row.note?.text ?? "") { old, new in
                        guard Self.breaks(in: new) > Self.breaks(in: old) else { return }
                        focused = draft.breakLine(row.id) ?? blank
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: writeRequest) { if writeRequest != 0 { focused = blank } }
        .onChange(of: focused) { old, new in
            if old != nil, old != new { draft.leave() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { draft.save() }
        }
        .onDisappear { draft.leave() }
    }

    private func line(_ row: Row) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.hair))
            // An empty field has no baseline to sit the pencil on.
            : AnyLayout(HStackLayout(alignment: row.note == nil ? .center : .firstTextBaseline, spacing: DS.Spacing.regular))
        return layout {
            time(row.note)
                .font(.subheadline.monospacedDigit())
                .frame(minWidth: timeWidth, minHeight: 44, alignment: .leading)
            TextField("Note", text: text(of: row), prompt: row.note == nil ? Text("Type a note…") : nil, axis: .vertical)
                .font(.body)
                .focused($focused, equals: row.id)
                .submitLabel(.next)
                .onSubmit { focused = blank }
                .accessibilityLabel(row.note.map { Text("Note at \(ClockTime.string($0.time))") } ?? Text("New note"))
            if showsDelete, let note = row.note {
                Button { draft.delete(note.id) } label: {
                    Image(systemName: "trash")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Delete Note"))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { focused = row.id }
    }

    @ViewBuilder
    private func time(_ note: TakeNote?) -> some View {
        if let note {
            let stamp = ClockTime.string(note.time)
            if let play {
                Button { play(note.time) } label: {
                    Text(verbatim: stamp)
                        .foregroundStyle(DS.Color.accentInk)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Play from Here"))
                .accessibilityValue(Text(verbatim: stamp))
            } else {
                Text(verbatim: stamp)
                    .foregroundStyle(DS.Color.accentInk)
                    .accessibilityHidden(true)
            }
        } else {
            Image(systemName: "square.and.pencil")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    /// The blank line becomes a note with its first character and keeps its id, so the field under the caret stays the same one. Read from the draft, not as last drawn: a field closing before the next draw sends back what it reads here.
    private func text(of row: Row) -> Binding<String> {
        Binding(get: { draft.pad.text(of: row.id) ?? "" }, set: { text in
            draft.write(row.id, text: text)
            guard row.id == blank else { return }
            if draft.pad.text(of: row.id) != nil {
                blank = UUID()
            } else if Self.breaks(in: text) > 0 {
                // Return in the blank line itself: a fresh field takes over, since this one would keep the break on show.
                blank = UUID()
                focused = blank
            }
        })
    }

    private static func breaks(in text: String) -> Int { text.count(where: \.isNewline) }
}
