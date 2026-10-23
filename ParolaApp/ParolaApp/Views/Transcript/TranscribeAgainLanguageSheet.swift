import SwiftUI
import ParolaCore

struct TranscribeAgainLanguageSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    var body: some View {
        let variants = model.transcribeAgainModels
        let runs = model.transcribeAgainModel(among: variants)
        let name = AppModel.modelLabel(runs)
        SheetFrame(title: "Choose a Language", onClose: { dismiss() }) {
            LanguageSearchList(
                current: model.transcriptLanguageCode,
                scope: model.transcribeAgainLanguages(among: variants),
                leading: LanguageChoices.leading(first: model.transcriptLanguageCode, recent: model.recentLanguages),
                noLanguage: nil,
                modelName: name,
                allowsUnsupported: false,
                searchLeaf: "TextField.Search",
                focusesSearch: true,
                pick: { code in
                    guard let code else { return }
                    model.chooseTranscribeAgainLanguage(code: code, label: SupportedLanguages.displayName(for: code))
                },
                searchText: $searchText
            )
        } footer: {
            HStack(spacing: DS.Spacing.small) {
                Spacer(minLength: DS.Spacing.small)
                Button("Cancel") { dismiss() }
                    .sheetSecondaryAction()
                    .keyboardShortcut(.cancelAction)
                    .axLeaf("Button.Cancel")
            }
        }
        .sheetDescription(Text("Languages \(name) can transcribe."))
        .sheetSize(width: 380, minHeight: 360, maxHeight: 600)
        .footerHasCancel()
        .task(id: runs) {
            guard LanguageChoices.engine(of: runs) == .appleSpeech else { return }
            await model.loadAppleSpeechLanguages()
        }
        .axBranch("TranscribeAgainLanguage")
    }
}
