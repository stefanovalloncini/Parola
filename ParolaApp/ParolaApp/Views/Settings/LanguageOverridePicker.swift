import SwiftUI
import ParolaCore

struct LanguageOverridePicker: View {
    @Environment(AppModel.self) private var model
    let noLanguageLabel: String
    /// The stored language, or empty for none.
    let current: String
    let leaf: String
    let searchLeaf: String
    let select: (String) -> Void
    @State private var choosingOther = false
    @State private var searchText = ""

    /// No language code reads like this, so the pop-up can tell the item from a pick.
    private static let otherLanguage = "other-language"

    var body: some View {
        let scope = LanguageChoices.dictationScope(model: model)
        let names = LanguageChoices.unique(LanguageChoices.leading(first: current.isEmpty ? nil : current, recent: model.recentLanguages))
        Picker("Language", selection: selection) {
            Text(noLanguageLabel).tag("")
            ForEach(names, id: \.self) { code in
                Text(verbatim: title(code, scope: scope)).tag(code)
            }
            Divider()
            Text("Other Language…").tag(Self.otherLanguage)
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(minWidth: 110, maxWidth: 150, alignment: .trailing)
        .axLeaf(leaf)
        .popover(isPresented: $choosingOther, arrowEdge: .bottom) {
            LanguageSearchList(
                current: current.isEmpty ? nil : current,
                scope: scope,
                leading: names,
                noLanguage: .init(title: noLanguageLabel, symbol: "globe"),
                modelName: LanguagePickerPopover.modelName(for: model.settings.selectedModel),
                allowsUnsupported: true,
                searchLeaf: searchLeaf,
                focusesSearch: true,
                pick: { code in
                    select(code ?? "")
                    choosingOther = false
                },
                searchText: $searchText
            )
            .frame(width: 300)
            .padding(.vertical, DS.Spacing.tight)
        }
        .task(id: model.settings.selectedModel) {
            guard LanguageChoices.engine(of: model.settings.selectedModel) == .appleSpeech else { return }
            await model.loadAppleSpeechLanguages()
        }
    }

    private var selection: Binding<String> {
        Binding(
            get: { current },
            set: { chosen in
                if chosen == Self.otherLanguage {
                    choosingOther = true
                } else {
                    select(chosen)
                }
            }
        )
    }

    private func title(_ code: String, scope: ParolaCore.SupportedLanguages) -> String {
        let name = SupportedLanguages.displayName(for: code)
        let modelName = LanguagePickerPopover.modelName(for: model.settings.selectedModel)
        guard let note = LanguagePickerPopover.supportNote(for: code, scope: scope, modelName: modelName) else { return name }
        return "\(name) — \(note)"
    }
}
