import SwiftUI
import ParolaCore

/// The quiet line under the title while a trimmed recording's original is in Recently Deleted, with Restore Original.
struct TrimmedLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let id = model.selectedEntryID, let line = model.trimmedLine(for: id) {
            HStack(spacing: DS.Spacing.small) {
                Text(verbatim: AppModel.trimmedLineText(trimmedOn: line.trimmedOn, keptUntil: line.keptUntil))
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Restore Original") { model.askToRestoreOriginal(of: id) }
                    .buttonStyle(.link)
                    .font(DS.Font.secondary)
                    .disabled(model.entryTrims.isBusy(id))
                    .axLeaf("Transcript.Button.RestoreOriginal")
            }
            .padding(.bottom, DS.Spacing.small)
            .axLeaf("Transcript.Label.Trimmed")
        }
    }
}

/// Under a summary, action items or chat that a trim left written from words no longer in the recording.
struct TrimStaleNote: View {
    let part: TrimStalePart
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.transcript?.isStaleAfterTrim(part) == true {
            Label {
                Text(verbatim: Self.text(for: part))
            } icon: {
                Image(systemName: "scissors")
            }
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .axLeaf("Transcript.Label.StaleAfterTrim")
        }
    }

    nonisolated static func text(for part: TrimStalePart, bundle: Bundle = .main) -> String {
        switch part {
        case .summary:
            String(localized: "Written before the recording was trimmed. Regenerate to match what is left.", bundle: bundle)
        case .actionItems:
            String(localized: "Found before the recording was trimmed. Find them again to match what is left.", bundle: bundle)
        case .chat:
            String(localized: "This chat started before the recording was trimmed.", bundle: bundle)
        }
    }
}
