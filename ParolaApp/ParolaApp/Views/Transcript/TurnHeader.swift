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

    private var timeText: String? { model.settings.transcriptTimestamps.text(heading.start) }

    /// A one-voice paragraph's header holds only its time, so with times hidden there is no header at all.
    static func isShown(_ heading: ContinuousChunks.Heading, timestamps: TranscriptTimestamps) -> Bool {
        heading.label != nil || timestamps.shown
    }

    var body: some View {
        let voiceItems = voiceItems
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
            if let label = heading.label { name(label) }
            if let timeText { timeButton(timeText) }
        }
        .contextMenu { MenuActionGroups(groups: [voiceItems, menuItems]).menuIcons() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [heading.label, voiceItems.isEmpty ? nil : VoiceNameAnswers.spokenMark, timeText].compactMap { $0 }.joined(separator: ", ")
        )
        .accessibilityAddTraits(.isHeader)
        .menuAccessibility([voiceItems, menuItems])
        .axLeaf("Chunk.TurnHeader")
    }

    private var canAssign: Bool { host.isEditable && speaker != nil && heading.label != nil }

    /// Confirm and Not Them, while the speaker's name is one Parola gave by voice.
    private var voiceItems: [MenuActionItem] {
        guard canAssign, let speaker, let person = model.peopleController.person(forSpeaker: speaker),
              model.openEntryVoiceNames[person.id] != nil else { return [] }
        return VoiceNameAnswers.items(person: person.id, model: model, leafPrefix: "Chunk.MenuItem")
    }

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
                AssignSpeakerPopover(label: speaker, turnAt: firstSegmentID) { onRenameLabel(speaker) }
                    .environment(model)
            }
            .axLeaf("Chunk.Button.Speaker")
        } else {
            text
        }
    }

    private func timeButton(_ time: String) -> some View {
        Button(action: playFromHere) {
            Text(verbatim: time)
                .font(DS.Font.transcriptTimestamp(step: textStep, monospaced: model.settings.monospacedTimestamps))
                .foregroundStyle(hoveringTime ? DS.Color.primaryText : DS.Color.secondaryText)
                .underline(hoveringTime)
        }
        .buttonStyle(.plain)
        .onHover { hoveringTime = $0 }
        .help("Play from here")
        .axLeaf("Chunk.Button.SeekTimestamp")
    }

    /// The right-click menu, which VoiceOver lists as the header's actions too.
    private var menuItems: [MenuActionItem] {
        var items: [MenuActionItem] = []
        if canAssign, let speaker, let label = heading.label {
            items.append(MenuActionItem(
                id: "assign", title: Text("Assign \(label)…"), symbol: "person.crop.circle", leaf: "Chunk.MenuItem.AssignSpeaker"
            ) { isAssigning = true })
            items.append(MenuActionItem(id: "rename", title: Text("Rename Label…"), symbol: "pencil", leaf: "Chunk.MenuItem.RenameLabel") {
                onRenameLabel(speaker)
            })
        }
        if host.playback.player != nil {
            let canPlay = firstSegmentID != nil
            items.append(MenuActionItem(
                id: "play", title: Text("Play from Here"), symbol: "play", isEnabled: { canPlay }, leaf: "Chunk.MenuItem.Play"
            ) { playFromHere() })
        }
        let copyText = copyText
        let model = model
        let host = host
        items.append(MenuActionItem(
            id: "copy", title: heading.label == nil ? Text("Copy Paragraph") : Text("Copy Turn"), symbol: "doc.on.doc",
            leaf: "Chunk.MenuItem.CopyTurn"
        ) {
            PersonalDataHider.copy(copyText(), of: host.transcript, from: model)
        })
        return items
    }

    private func playFromHere() {
        guard let firstSegmentID else { return }
        host.playback.chooseSegment(id: firstSegmentID)
    }
}
