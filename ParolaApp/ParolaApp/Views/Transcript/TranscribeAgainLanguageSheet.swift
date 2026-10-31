import SwiftUI
import ParolaCore

struct TranscribeAgainLanguageSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    var body: some View {
        let variants = model.transcribeAgainModels
        let firstRun = model.languageSheetIsForFirstRun
        let runs = firstRun ? model.firstTranscribeModel : model.transcribeAgainModel(among: variants)
        let current = firstRun ? model.firstTranscribeLanguage : model.transcriptLanguageCode
        let name = AppModel.modelLabel(runs)
        SheetFrame(title: "Choose a Language", onClose: { dismiss() }) {
            LanguageSearchList(
                current: current,
                scope: model.transcribeAgainLanguages(among: variants, firstRun: firstRun),
                leading: LanguageChoices.leading(first: current, recent: model.recentLanguages),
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
        .sheetSize(width: 420, minHeight: 360, maxHeight: 600)
        .footerHasCancel()
        .task(id: runs) {
            guard LanguageChoices.engine(of: runs) == .appleSpeech else { return }
            await model.loadAppleSpeechLanguages()
        }
        .axBranch("TranscribeAgainLanguage")
    }
}
