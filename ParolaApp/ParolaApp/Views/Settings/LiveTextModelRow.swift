import SwiftUI
import ParolaCore

/// The model live text runs on, shared by Live Captions and a recording's live transcript.
struct LiveTextModelRow: View {
    let axID: String
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        SettingRow("Live text model", descriptionVerbatim: description) {
            Picker("", selection: $settings.liveTextModelRaw) {
                Text("Automatic (\(AppModel.modelLabel(model.liveTextChoice.model)))").tag("")
                Divider()
                ForEach(choices) { Text(verbatim: $0.displayName).tag($0.id) }
                if !model.settings.liveTextModelRaw.isEmpty, !choices.contains(where: { $0.id == model.settings.liveTextModelRaw }) {
                    Text(verbatim: AppModel.modelLabel(model.settings.liveTextModelRaw)).tag(model.settings.liveTextModelRaw)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(minWidth: 220, alignment: .trailing)
            .axLeaf(axID)
        }
    }

    private var choices: [ModelVariant] {
        ModelCatalog.listedVariants(isInstalled: model.modelResidency.isInstalled).filter {
            model.modelResidency.isInstalled($0.id) && ModelCatalog.canStream(id: $0.id, for: .captions)
        }
    }

    private var description: String {
        var text = String(localized: "Used by Live Captions and by the live transcript of a recording. Automatic picks Parakeet when it's installed and knows the language, since it needs less power than Whisper.")
        if ModelCatalog.variant(id: model.liveTextChoice.model)?.engineID == .whisperKit {
            text += " " + String(localized: "Whisper models use more power for live text, which can warm up the Mac during a long call.")
        }
        return text
    }
}
