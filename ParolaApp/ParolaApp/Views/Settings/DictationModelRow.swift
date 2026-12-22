import SwiftUI
import ParolaCore

struct DictationModelRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        let groups = installedGroups
        LabeledContent {
            Picker("", selection: $settings.dictationModelRaw) {
                Text("Same as transcription: \(AppModel.modelLabel(model.settings.selectedModel))").tag("")
                ForEach(groups, id: \.0) { category, variants in
                    Section(category.title) {
                        ForEach(variants, id: \.id) { Text(verbatim: $0.displayName).tag($0.id) }
                    }
                }
                if !model.settings.dictationModelRaw.isEmpty, !groups.contains(where: { $0.1.contains { $0.id == model.settings.dictationModelRaw } }) {
                    Text(verbatim: AppModel.modelLabel(model.settings.dictationModelRaw)).tag(model.settings.dictationModelRaw)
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
            ForEach(modelsForTheLanguage) { variant in
                Button("Use \(variant.displayName)") { settings.dictationModelRaw = variant.id }
                    .buttonStyle(.quiet)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DS.Color.accentInk)
                    .help("Dictation uses this model from now on.")
                    .axLeaf("Dictation.Button.UseModel")
            }
        }
    }

    /// Up to two models that speak the chosen language when the one dictation runs on doesn't, installed ones first.
    private var modelsForTheLanguage: [ModelVariant] {
        guard let language = model.settings.selectedLanguage else { return [] }
        let installed = Set(model.availableModels.filter(\.isInstalled).map(\.name))
        let runs = ModelCatalog.dictationModel(
            picked: model.dictationPickedModel, language: language, isInstalled: { installed.contains($0) }
        ).model
        guard ModelCatalog.staticCapabilities(forID: runs)?.supportedLanguages.allows(language) == false else { return [] }
        let speaking = ModelCatalog.dictationVariants(
            language: language, isInstalled: { installed.contains($0) }, memory: model.physicalMemoryBytes
        )
        return Array((speaking.filter { installed.contains($0.id) } + speaking.filter { !installed.contains($0.id) }).prefix(2))
    }

    private var installedGroups: [(ModelCategory, [ModelVariant])] {
        let installed = Set(model.availableModels.filter(\.isInstalled).map(\.name))
        return ModelCatalog.groupedForPicker(isInstalled: { installed.contains($0) }).compactMap { category, variants in
            let kept = variants.filter { installed.contains($0.id) && ModelCatalog.canStream(id: $0.id, for: .dictation) }
            return kept.isEmpty ? nil : (category, kept)
        }
    }
}
