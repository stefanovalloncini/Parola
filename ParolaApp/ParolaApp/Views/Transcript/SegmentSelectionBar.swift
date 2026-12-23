import AppKit
import SwiftUI
import ParolaCore

/// What acts on the picked segments: copy them, merge them, give them a speaker, delete them, or let go.
struct SegmentSelectionBar: View {
    let ids: Set<TranscriptSegment.ID>
    let onClear: () -> Void
    var pasteboard: NSPasteboard = .general

    @Environment(AppModel.self) private var model

    var body: some View {
        let choices = model.peopleController.segmentSpeakerChoices(peopleLimit: 10)
        HStack(spacing: DS.Spacing.small) {
            Text("\(ids.count) selected")
                .font(DS.Font.bodyStrong)
                .monospacedDigit()
                .padding(.leading, DS.Spacing.regular)
            Button("Copy", systemImage: "doc.on.doc") {
                PersonalDataHider.copy(Self.copiedText(of: ids, in: model.transcript), of: model.transcript, from: model, to: pasteboard)
            }
            .help("Copy the selected segments with their speakers' names")
            .axLeaf("Selection.Button.Copy")
            Button("Merge", systemImage: "arrow.triangle.merge") {
                model.mergeSegments(ids: ids)
                onClear()
            }
            .disabled(!model.canMergeSegments(ids: ids))
            .help(model.canMergeSegments(ids: ids)
                ? String(localized: "Join the selected segments into one")
                : String(localized: "Merge needs two or more segments that sit next to each other"))
            .axLeaf("Selection.Button.Merge")
            Menu("Assign", systemImage: "person.crop.circle") {
                ForEach(choices.speakers, id: \.self) { name in
                    Button(name) { model.assignSpeaker(name, toSegmentIDs: ids) }
                }
                if !choices.speakers.isEmpty { Divider() }
                ForEach(choices.people.top) { person in
                    Button(person.name) { model.assignSpeaker(person.name, toSegmentIDs: ids) }
                }
                MorePeopleMenu(people: choices.people.more) { model.assignSpeaker($0.name, toSegmentIDs: ids) }
                Divider()
                Button("No Speaker") { model.assignSpeaker(nil, toSegmentIDs: ids) }
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .axLeaf("Selection.Menu.Assign")
            Button("Cut from Recording…", systemImage: "scissors") {
                model.openTrimSheetForSelection(cuttingLines: ids)
            }
            .disabled(!model.canTrimSelectedEntryAudio)
            .help("Cut the selected lines out of the recording")
            .axLeaf("Selection.Button.CutFromRecording")
            Button("Delete", systemImage: "trash", role: .destructive) {
                model.deleteSegments(ids: ids)
                onClear()
            }
            .axLeaf("Selection.Button.Delete")
            Button(action: onClear) {
                Image(systemName: "xmark")
            }
            .buttonStyle(GlyphButtonStyle(form: .circle))
            .help("Clear the selection")
            .accessibilityLabel("Clear the selection")
            .axLeaf("Selection.Button.Clear")
        }
        .buttonStyle(DSPillButtonStyle(kind: .quiet, size: .compact))
        .padding(.vertical, DS.Spacing.snug)
        .padding(.trailing, DS.Spacing.small)
        .glassEffect(.regular, in: Capsule())
        .padding(.bottom, DS.Spacing.regular)
        .accessibilityElement(children: .contain)
        .axLeaf("Transcript.SelectionBar")
    }

    /// The picked segments in transcript order, laid out as Copy Transcript lays them out, every turn opened by its speaker's name.
    static func copiedText(of ids: Set<TranscriptSegment.ID>, in transcript: Transcript?) -> String {
        let picked = transcript?.segments.filter { ids.contains($0.id) } ?? []
        return TranscriptParagraphRule.plainText(segments: picked, includeSpeakerLabels: true)
    }
}
