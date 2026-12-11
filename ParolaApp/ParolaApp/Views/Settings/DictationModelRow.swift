import SwiftUI
import ParolaCore

struct DictationModelRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let groups = installedGroups
        LabeledContent {
            Picker("", selection: $model.dictationModelRaw) {
                Text("Same as transcription: \(AppModel.modelLabel(model.settings.selectedModel))").tag("")
                ForEach(groups, id: \.0) { category, variants in
                    Section(category.title) {
                        ForEach(variants, id: \.id) { Text(verbatim: $0.displayName).tag($0.id) }
                    }
                }
                if !model.dictationModelRaw.isEmpty, !groups.contains(where: { $0.1.contains { $0.id == model.dictationModelRaw } }) {
                    Text(verbatim: AppModel.modelLabel(model.dictationModelRaw)).tag(model.dictationModelRaw)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(minWidth: 220, alignment: .trailing)
            .axLeaf("Dictation.Picker.Model")
        } label: {
            Text("Model")
            Text("Use a faster model for dictation and keep the most accurate one for files. “Same as transcription” follows the default model.")
            ForEach(model.dictationModelWarnings, id: \.self) { warning in
                SettingsWarning(warning)
                    .font(.subheadline)
                    .axLeaf("Dictation.Label.ModelWarning")
            }
        }
    }

    private var installedGroups: [(ModelCategory, [ModelVariant])] {
        let installed = Set(model.availableModels.filter(\.isInstalled).map(\.name))
        return ModelCatalog.groupedForPicker(isInstalled: { installed.contains($0) }).compactMap { category, variants in
            let kept = variants.filter { installed.contains($0.id) && ModelCatalog.canStream(id: $0.id, for: .dictation) }
            return kept.isEmpty ? nil : (category, kept)
        }
    }
}
