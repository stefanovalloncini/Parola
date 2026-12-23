import SwiftUI
import ParolaCore
import ParolaDictation

struct WorkflowRow: View {
    let app: (bundleID: String, name: String)
    let isRemovable: Bool
    @Environment(AppModel.self) private var model
    @State private var isAddingRule = false
    @State private var draftPattern = ""

    private var isBrowser: Bool { BrowserURLResolver.supportedBundleIDs.contains(app.bundleID) }

    private var urlRules: [DictationWorkflow] {
        model.urlDictationRules(for: app.bundleID)
    }

    var body: some View {
        SettingRow(titleVerbatim: app.name) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    promptPicker
                    languagePicker
                    insertionPicker
                    sendPicker
                    if isRemovable {
                        Button(role: .destructive) {
                            model.removeDictationOverride(for: app.bundleID)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .axLeaf("Workflow.Button.RemoveOverride")
                    }
                }
                if isBrowser {
                    ForEach(Array(urlRules.enumerated()), id: \.offset) { idx, rule in
                        URLRuleRow(app: app, index: idx, rule: rule)
                    }
                    if isAddingRule {
                        draftRuleRow
                    } else {
                        HStack {
                            Button {
                                isAddingRule = true
                            } label: {
                                Label("Add a Website", systemImage: "plus.circle")
                                    .font(DS.Font.secondary)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(DS.Color.secondaryText)
                            .axLeaf("Workflow.Button.AddURLRule")
                            Spacer()
                        }
                    }
                }
            }
        }
    }

    private var draftRuleRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "link")
                .foregroundStyle(DS.Color.secondaryText)
                .frame(width: 14)
            TextField("Example: gmail.com", text: $draftPattern, prompt: Text("Example: gmail.com"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 160)
                .onSubmit(commitDraftRule)
                .axLeaf("Workflow.TextField.NewURLRule")
            Button("Add", action: commitDraftRule)
                .disabled(draftPattern.trimmingCharacters(in: .whitespaces).isEmpty)
                .axLeaf("Workflow.Button.ConfirmURLRule")
            Button {
                isAddingRule = false
                draftPattern = ""
            } label: {
                Image(systemName: "xmark.circle")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(DS.Color.secondaryText)
            .axLeaf("Workflow.Button.CancelURLRule")
            Spacer()
        }
        .padding(.leading, DS.Spacing.snug)
    }

    private func commitDraftRule() {
        let pattern = draftPattern.trimmingCharacters(in: .whitespaces)
        guard !pattern.isEmpty else { return }
        model.addDictationURLRule(for: app.bundleID, pattern: pattern)
        draftPattern = ""
        isAddingRule = false
    }

    private var promptPicker: some View {
        Picker("Cleanup prompt", selection: promptBinding) {
            Text("Default style").tag("")
            Text("Fits the app").tag(DictationModePreset.fitsAppID)
            Text("Voice").tag(DictationModePreset.voiceID)
            ForEach(Prompt.dictationBuiltIns + model.cachedDictationUserPrompts) { prompt in
                Text(verbatim: prompt.displayName()).tag(prompt.id.uuidString)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(maxWidth: 190, alignment: .trailing)
        .help("Cleanup style")
        .axLeaf("Workflow.Picker.Prompt")
    }

    private var languagePicker: some View {
        LanguageOverridePicker(
            noLanguageLabel: String(localized: "Default language"),
            current: model.dictationOverrideLanguage(for: app.bundleID),
            leaf: "Workflow.Picker.Language",
            searchLeaf: "Workflow.TextField.LanguageSearch"
        ) { model.setDictationOverrideLanguage($0, for: app.bundleID) }
    }

    private var insertionPicker: some View {
        Picker("Insert with", selection: insertionBinding) {
            Text("Paste").tag(DictationInsertionMode.paste)
            Text("Keystrokes").tag(DictationInsertionMode.keystroke)
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .fixedSize()
        .help("How the text goes in: pasted, or typed letter by letter for apps that don't take a paste")
        .axLeaf("Workflow.Picker.Insertion")
    }

    private var sendPicker: some View {
        Picker("Send after inserting", selection: sendBinding) {
            Text("Send: Default").tag(SendChoice.followGlobal)
            Text("Send: Never").tag(SendChoice.never)
            Text("Send: Always").tag(SendChoice.always)
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .fixedSize()
        .help("Whether Parola presses Return after the text")
        .axLeaf("Workflow.Picker.Send")
    }

    private enum SendChoice: Hashable {
        case followGlobal, never, always

        init(_ sends: Bool?) {
            switch sends {
            case nil: self = .followGlobal
            case false: self = .never
            case true: self = .always
            }
        }

        var sends: Bool? {
            switch self {
            case .followGlobal: nil
            case .never: false
            case .always: true
            }
        }
    }

    private var sendBinding: Binding<SendChoice> {
        Binding(
            get: { SendChoice(model.dictationOverrideSends(for: app.bundleID)) },
            set: { model.setDictationOverrideSends($0.sends, for: app.bundleID) }
        )
    }

    private var promptBinding: Binding<String> {
        Binding(
            get: { model.dictationOverridePromptID(for: app.bundleID) },
            set: { model.setDictationOverridePromptID($0, for: app.bundleID) }
        )
    }

    private var insertionBinding: Binding<DictationInsertionMode> {
        Binding(
            get: { model.dictationOverrideInsertion(for: app.bundleID) },
            set: { model.setDictationOverrideInsertion($0, for: app.bundleID) }
        )
    }
}
