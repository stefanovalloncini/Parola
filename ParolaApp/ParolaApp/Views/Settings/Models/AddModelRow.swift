import SwiftUI
import ParolaCore

/// The last row of On This Mac: copies a WhisperKit model folder of the person's own into Added Models.
struct AddModelRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.hair) {
            HStack(spacing: 8) {
                Text("Add a WhisperKit model folder of your own, or drop one on this pane. Parola copies it and never goes online for it.")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if model.isAddingModel {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(String(localized: "Copying the model…"))
                }
                Button("Add Model…") { model.chooseModelToAdd() }
                    .disabled(model.isAddingModel)
                    .axLeaf("Models.Button.AddModel")
            }
            if let problem = model.addModelProblem {
                SettingsWarning(problem)
                    .font(DS.Font.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .axLeaf("Models.Label.AddModelProblem")
            }
        }
    }
}
