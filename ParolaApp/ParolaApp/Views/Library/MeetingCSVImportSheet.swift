import SwiftUI
import ParolaCore

/// What a CSV file holds before it comes in: the meetings it adds, and the rows it skips and why.
struct MeetingCSVImportSheet: View {
    let csv: MeetingCSVController
    let preview: MeetingCSVController.Preview

    private var reading: MeetingCSV.Reading { preview.reading }

    var body: some View {
        SheetFrame(
            title: "Import Meetings",
            onClose: { csv.cancelPreview() },
            content: { contentBody },
            footer: { footerBody }
        )
        .sheetDescription(
            reading.records.isEmpty
                ? Text("Nothing in this file can come in: every row is already in your library or can't be read.")
                : Text("Each meeting becomes a transcript without audio. Transcripts already in your library stay as they are."),
            leaf: "MeetingCSV.Text.Summary"
        )
        .sheetSize(width: 440, minHeight: 200, maxHeight: 420)
        .footerHasCancel()
        .axBranch("MeetingCSV")
    }

    private var contentBody: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.snug) {
            count("To import", reading.records.count, strong: true)
                .axLeaf("MeetingCSV.Text.ToImport")
            if reading.skippedCount > 0 {
                count("Skipped", reading.skippedCount, strong: true)
                    .axLeaf("MeetingCSV.Text.Skipped")
                ForEach(MeetingCSV.Skip.allCases, id: \.self) { reason in
                    if let skipped = reading.skipped[reason] {
                        count(Self.label(for: reason), skipped, strong: false)
                            .padding(.leading, DS.Spacing.regular)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Spacing.regular)
    }

    private func count(_ label: LocalizedStringKey, _ value: Int, strong: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
            Text(label)
                .font(strong ? DS.Font.bodyStrong : DS.Font.secondary)
                .foregroundStyle(strong ? DS.Color.primaryText : DS.Color.secondaryText)
            Spacer(minLength: DS.Spacing.small)
            Text(verbatim: value.formatted())
                .font(strong ? DS.Font.bodyDigits : DS.Font.secondaryDigits)
                .foregroundStyle(strong ? DS.Color.primaryText : DS.Color.secondaryText)
        }
    }

    static func label(for reason: MeetingCSV.Skip) -> LocalizedStringKey {
        switch reason {
        case .missingField: "No id, title or date"
        case .badDate: "A date Parola can't read"
        case .duplicate: "Already imported"
        case .wrongFieldCount: "Wrong number of fields"
        }
    }

    private var footerBody: some View {
        HStack(spacing: DS.Spacing.small) {
            Spacer(minLength: 0)
            Button("Cancel") { csv.cancelPreview() }
                .sheetSecondaryAction()
                .keyboardShortcut(.cancelAction)
                .axLeaf("MeetingCSV.Button.Cancel")
            Button("Import") { csv.importPreviewed() }
                .sheetPrimaryAction()
                .keyboardShortcut(.defaultAction)
                .disabled(reading.records.isEmpty)
                .axLeaf("MeetingCSV.Button.Import")
        }
    }
}

extension View {
    /// The import's preview sheet over the main window.
    func meetingCSVImportSheet(_ csv: MeetingCSVController) -> some View {
        sheet(item: Binding(get: { csv.preview }, set: { if $0 == nil { csv.cancelPreview() } })) { preview in
            MeetingCSVImportSheet(csv: csv, preview: preview)
        }
    }
}
