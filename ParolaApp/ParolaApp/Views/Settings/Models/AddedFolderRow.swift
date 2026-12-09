import SwiftUI
import ParolaCore

/// A folder in Added Models that can't run: its name, why, and a way to move it to the Trash.
struct AddedFolderRow: View {
    let folder: AddedModelFolder
    let isRemoving: Bool
    let onRemove: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "folder.badge.questionmark")
                .foregroundStyle(DS.Color.secondaryText)
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: folder.name)
                    .font(DS.Font.bodyStrong)
                if let problem = folder.problem {
                    SettingsWarning(AppModel.addedModelText(problem))
                        .font(DS.Font.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .axLeaf("Models.Label.AddedFolderProblem")
                }
            }
            Spacer()
            if isRemoving {
                ProgressView().controlSize(.small)
            } else {
                Button(action: onRemove) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(DS.Color.secondaryText)
                .help("Move this folder to the Trash")
                .accessibilityLabel(String(localized: "Remove \(folder.name)"))
                .axLeaf("Models.Button.RemoveAddedFolder")
            }
        }
    }
}
