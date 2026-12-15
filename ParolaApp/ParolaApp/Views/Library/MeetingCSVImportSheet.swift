import SwiftUI
import ParolaCore

/// A CSV file's meetings: what comes in and what is skipped, then the import's progress, then how it ended.
struct MeetingCSVImportSheet: View {
    let csv: MeetingCSVController
    let preview: MeetingCSVController.Preview

    private var reading: MeetingCSV.Reading { preview.reading }

    var body: some View {
        SheetFrame(
            title: "Import Meetings",
            onClose: { csv.close() },
            content: { contentBody },
            footer: { footerBody }
        )
        .sheetDescription(description, leaf: "MeetingCSV.Text.Summary")
        .sheetSize(width: 440, minHeight: 200, maxHeight: 420)
        .footerHasCancel()
        .interactiveDismissDisabled(isImporting)
        .axBranch("MeetingCSV")
    }

    private var isImporting: Bool {
        if case .importing = csv.stage { true } else { false }
    }

    private var description: Text {
        switch csv.stage {
        case .reviewing:
            reading.records.isEmpty
                ? Text("Nothing in this file can come in: every row is already in your library or can't be read.")
                : Text("Each meeting becomes a transcript without audio. Transcripts already in your library stay as they are.")
        case .importing(let done, let total):
            Text("Importing \(done) of \(total)…")
        case .finished(let outcome):
            Text("Imported \(outcome.imported) meetings.")
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.snug) {
            switch csv.stage {
            case .reviewing:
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
            case .importing(let done, let total):
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                    .axLeaf("MeetingCSV.Progress.Import")
            case .finished(let outcome):
                if outcome.skipped > 0 {
                    count("Skipped", outcome.skipped, strong: false)
                }
                if outcome.notImported > 0 {
                    count("Not imported", outcome.notImported, strong: false)
                }
                if let failure = outcome.failure {
                    Text("Couldn't save the imported meetings: \(failure)")
                        .font(DS.Font.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .axLeaf("MeetingCSV.Text.Failure")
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
        case .dateOutOfRange: "A date before 1990 or over a year ahead"
        case .duplicate: "Already imported"
        case .wrongFieldCount: "Wrong number of fields"
        }
    }

    @ViewBuilder
    private var footerBody: some View {
        HStack(spacing: DS.Spacing.small) {
            Spacer(minLength: 0)
            switch csv.stage {
            case .reviewing:
                Button("Cancel") { csv.close() }
                    .sheetSecondaryAction()
                    .keyboardShortcut(.cancelAction)
                    .axLeaf("MeetingCSV.Button.Cancel")
                Button("Import") { csv.importPreviewed() }
                    .sheetPrimaryAction()
                    .keyboardShortcut(.defaultAction)
                    .disabled(reading.records.isEmpty)
                    .axLeaf("MeetingCSV.Button.Import")
            case .importing:
                Button("Cancel") { csv.close() }
                    .sheetSecondaryAction()
                    .keyboardShortcut(.cancelAction)
                    .axLeaf("MeetingCSV.Button.Stop")
            case .finished:
                Button("Done") { csv.close() }
                    .sheetPrimaryAction()
                    .keyboardShortcut(.defaultAction)
                    .axLeaf("MeetingCSV.Button.Done")
            }
        }
    }
}

extension View {
    /// The import's sheet over the main window.
    func meetingCSVImportSheet(_ csv: MeetingCSVController) -> some View {
        sheet(item: Binding(get: { csv.preview }, set: { if $0 == nil { csv.close() } })) { preview in
            MeetingCSVImportSheet(csv: csv, preview: preview)
        }
    }
}
