import SwiftUI
import ParolaCore

/// Transcript ▸ Translate To, Show Translation and Remove Translation. Its own view, so the transcript reads behind it don't rebuild the rest of the menu.
struct TranslateMenu: View {
    let model: AppModel

    var body: some View {
        let targets = TranslationTargets.offered(by: model)
        let kept = TranslationTargets.named(from: model.transcript?.translations.map(\.targetLanguage) ?? [], excluding: nil)
        // SwiftUI greys a disabled menu's or picker's choices but not its own item, so one that can't be used is a plain item.
        if model.mainTranscriptCommandsEnabled && model.canTranslateTranscript {
            Menu("Translate To") {
                ForEach(targets, id: \.code) { target in
                    Button(target.name) { Task { await model.translateTranscript(to: target.code) } }
                }
            }
            .axLeaf("Menu.Transcript.TranslateTo")
        } else {
            Button("Translate To") {}
                .disabled(true)
                .help(model.translationBusyReason ?? "")
                .axLeaf("Menu.Transcript.TranslateTo")
        }
        if model.mainTranscriptCommandsEnabled && kept.count >= 2 {
            Picker("Show Translation", selection: shownLanguage) {
                ForEach(kept, id: \.code) { language in
                    Text(verbatim: language.name).tag(language.code)
                }
            }
            .axLeaf("Menu.Transcript.ShowTranslation")
        } else {
            Button("Show Translation") {}
                .disabled(true)
                .axLeaf("Menu.Transcript.ShowTranslation")
        }
        Button("Remove Translation") { Task { await model.removeTranslation() } }
            .disabled(!model.mainTranscriptCommandsEnabled || model.transcript?.translation == nil)
            .axLeaf("Menu.Transcript.RemoveTranslation")
    }

    private var shownLanguage: Binding<String> {
        Binding(
            get: { model.transcript?.translation?.targetLanguage ?? "" },
            set: { language in Task { await model.showTranslation(into: language) } }
        )
    }
}
