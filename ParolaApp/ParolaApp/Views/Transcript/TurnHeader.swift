import SwiftUI
import ParolaCore

/// The line that opens a turn in Paragraphs: who spoke, and when. A one-voice paragraph shows the time alone.
struct TurnHeader: View {
    let host: TranscriptHost
    let heading: ContinuousChunks.Heading
    let speaker: String?
    let firstSegmentID: TranscriptSegment.ID?
    let copyText: () -> String
    @Binding var isAssigning: Bool
    let onRenameLabel: (String) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.transcriptTextStep) private var textStep
    @State private var hoveringName = false
    @State private var hoveringTime = false

    private var timeText: String { Timecode.format(heading.start) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
            if let label = heading.label { name(label) }
            timeButton
        }
        .contextMenu { menu.menuIcons() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(heading.label.map { "\($0), \(timeText)" } ?? timeText)
        .accessibilityAddTraits(.isHeader)
        .accessibilityAction(named: Text("Play from Here")) { playFromHere() }
        .accessibilityAction(named: Text("Assign Speaker…")) { if canAssign { isAssigning = true } }
        .axLeaf("Chunk.TurnHeader")
    }

    private var canAssign: Bool { host.isEditable && speaker != nil && heading.label != nil }

    @ViewBuilder
    private func name(_ label: String) -> some View {
        let color = speaker.map { host.speakerColor(for: $0) } ?? DS.Color.primaryText
        let text = Text(label)
            .font(DS.Font.transcriptLabel(step: textStep))
            .foregroundStyle(color)
        if canAssign, let speaker {
            Button {
                isAssigning = true
            } label: {
                HStack(spacing: DS.Spacing.hair) {
                    text
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(DS.Color.secondaryText)
                        .opacity(hoveringName || isAssigning ? 1 : 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoveringName = $0 }
            .help(host.hasPerson(forSpeaker: speaker)
                ? String(localized: "Click to reassign this speaker")
                : String(localized: "Unknown speaker, click to assign"))
            .popover(isPresented: $isAssigning, arrowEdge: .bottom) {
                AssignSpeakerPopover(label: speaker) { onRenameLabel(speaker) }
                    .environment(model)
            }
            .axLeaf("Chunk.Button.Speaker")
        } else {
            text
        }
    }

    private var timeButton: some View {
        Button(action: playFromHere) {
            Text(timeText)
                .font(DS.Font.transcriptTimestamp(step: textStep, monospaced: model.monospacedTimestamps))
                .foregroundStyle(hoveringTime ? DS.Color.primaryText : DS.Color.secondaryText)
                .underline(hoveringTime)
        }
        .buttonStyle(.plain)
        .onHover { hoveringTime = $0 }
        .help("Play from here")
        .axLeaf("Chunk.Button.SeekTimestamp")
    }

    @ViewBuilder
    private var menu: some View {
        if canAssign, let speaker, let label = heading.label {
            Button("Assign \(label)…", systemImage: "person.crop.circle") { isAssigning = true }
                .axLeaf("Chunk.MenuItem.AssignSpeaker")
            Button("Rename Label…", systemImage: "pencil") { onRenameLabel(speaker) }
                .axLeaf("Chunk.MenuItem.RenameLabel")
        }
        Button("Play from Here", systemImage: "play") { playFromHere() }
            .disabled(firstSegmentID == nil)
            .axLeaf("Chunk.MenuItem.Play")
        Button("Copy Turn", systemImage: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(copyText(), forType: .string)
        }
        .axLeaf("Chunk.MenuItem.CopyTurn")
    }

    private func playFromHere() {
        guard let firstSegmentID else { return }
        host.playback.chooseSegment(id: firstSegmentID)
    }
}
