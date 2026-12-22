import SwiftUI
import ParolaCore

/// The notepad beside the Stage's words, or under them where the window is too narrow for two columns.
struct StageNotes: View {
    let take: RecordingSession
    let isOnScreen: Bool
    let startsWriting: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var displayScale

    /// Kept from take to take. No dot in the key: `@AppStorage` observes through KVO, which reads a dot as a key path.
    static let shownKey = "stageNotesShown"
    /// The narrowest Stage that still gives the words and the notes a column each.
    nonisolated static let besideWidth: CGFloat = 760
    nonisolated static let maxWidth: CGFloat = 1180
    nonisolated static let height: CGFloat = 220
    nonisolated static let minHeight: CGFloat = 88

    var body: some View {
        ScrollView {
            NoteLines(
                notes: take.notes,
                newest: { [model, id = take.takeID] in model.takeNoteText($0, of: id) },
                startsWriting: startsWriting,
                write: { [model, id = take.takeID] line, text, _ in model.writeTakeNote(line, text: text, of: id) },
                leave: { [model, id = take.takeID] in model.leaveTakeNote(of: id) },
                keyboard: { [model, id = take.takeID] has in model.notepadKeyboard(has, of: id) },
                now: { StageClock(take: take, font: model.settings.monospacedTimestamps ? DS.Font.mono : DS.Font.secondaryDigits, ticks: isOnScreen) }
            )
            .padding(DS.Spacing.medium)
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .disabled(!take.takesNotes)
        .background(RoundedRectangle(cornerRadius: DS.Radius.regular, style: .continuous).fill(DS.Color.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.regular, style: .continuous)
                .strokeBorder(DS.Palette.divider, lineWidth: 1 / displayScale)
        )
        .padding(.horizontal, DS.Spacing.large)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Notes")
        .axBranch("Stage.Notes")
    }
}
