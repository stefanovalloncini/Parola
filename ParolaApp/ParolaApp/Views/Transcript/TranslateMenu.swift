import SwiftUI
import ParolaCore

/// Transcript ▸ Translate To, Show Translation and Remove Translation. Its own view, so the transcript reads behind it don't rebuild the rest of the menu.
struct TranslateMenu: View {
    let model: AppModel

    var body: some View {
        let targets = TranslationTargets.offered(by: model)
        let kept = TranslationTargets.named(from: model.transcript?.translations.map(\.targetLanguage) ?? [], excluding: nil)
        Menu("Translate To") {
            ForEach(targets, id: \.code) { target in
                Button(target.name) { Task { await model.translateTranscript(to: target.code) } }
            }
        }
        .disabled(!model.mainTranscriptCommandsEnabled || !model.canTranslateTranscript)
        .axLeaf("Menu.Transcript.TranslateTo")
        Picker("Show Translation", selection: shownLanguage) {
            ForEach(kept, id: \.code) { language in
                Text(verbatim: language.name).tag(language.code)
            }
        }
        .disabled(!model.mainTranscriptCommandsEnabled || kept.count < 2)
        .axLeaf("Menu.Transcript.ShowTranslation")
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
