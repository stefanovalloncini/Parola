import AppKit
import SwiftUI
import ParolaCore
import ParolaDictation

struct URLRuleRow: View {
    let app: (bundleID: String, name: String)
    let index: Int
    let rule: DictationWorkflow
    @Environment(AppModel.self) private var model
    @State private var draftPattern = ""
    @State private var automationDenied = false
    @FocusState private var patternFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            fields
            if automationDenied { deniedLine }
        }
        .task(id: app.bundleID) { await checkAutomation() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await checkAutomation() }
        }
    }

    private func checkAutomation() async {
        automationDenied = await model.browserDeniesAutomation(app.bundleID)
    }

    private var deniedLine: some View {
        HStack(spacing: DS.Spacing.small) {
            Text("Parola isn't allowed to read \(app.name)'s address, so this rule can't apply.")
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .axLeaf("URLRule.Text.AutomationDenied")
            Button("Open System Settings…") { SystemCapturePermissions.openSystemSettings(pane: "Privacy_Automation") }
                .buttonStyle(.link)
                .font(DS.Font.secondary)
                .axLeaf("URLRule.Button.OpenAutomation")
        }
        .padding(.leading, DS.Spacing.snug + 22)
    }

    private var fields: some View {
        HStack(spacing: 8) {
            Image(systemName: "link")
                .foregroundStyle(DS.Color.secondaryText)
                .frame(width: 14)
            TextField("Example: gmail.com", text: $draftPattern, prompt: Text("Example: gmail.com"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 140)
                .focused($patternFocused)
                .onAppear { draftPattern = rule.urlPattern ?? "" }
                .onChange(of: rule.urlPattern) { draftPattern = rule.urlPattern ?? "" }
                .onSubmit { commitPattern() }
                .onChange(of: patternFocused) {
                    if !patternFocused { commitPattern() }
                }
                .axLeaf("URLRule.TextField.Pattern")

            Picker("Cleanup prompt", selection: promptBinding) {
                Text("Same as app").tag("")
                Text("Fits the app").tag(DictationModePreset.fitsAppID)
                ForEach(Prompt.dictationBuiltIns) { prompt in
                    Text(verbatim: prompt.displayName()).tag(prompt.id.uuidString)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 130)
            .axLeaf("URLRule.Picker.Prompt")

            LanguageOverridePicker(
                noLanguageLabel: String(localized: "Same as app"),
                current: rule.language ?? "",
                leaf: "URLRule.Picker.Language",
                searchLeaf: "URLRule.TextField.LanguageSearch"
            ) { newValue in
                model.updateDictationURLRule(for: app.bundleID, at: index) {
                    $0.language = newValue.isEmpty ? nil : newValue
                }
            }

            Picker("Insert with", selection: insertionBinding) {
                Text("Same as app").tag(DictationInsertionMode?.none)
                Text("Paste").tag(DictationInsertionMode?.some(.paste))
                Text("Keystrokes").tag(DictationInsertionMode?.some(.keystroke))
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 130)
            .axLeaf("URLRule.Picker.Insertion")

            Button(role: .destructive) {
                model.removeDictationURLRule(for: app.bundleID, at: index)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(DS.Color.secondaryText)
            .axLeaf("URLRule.Button.Remove")
        }
        .padding(.leading, DS.Spacing.snug)
    }

    // Commits on submit or focus loss. An empty pattern reverts to the stored value —
    // deleting the rule is the minus button's job, not a side effect of clearing the field.
    private func commitPattern() {
        let trimmed = draftPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            draftPattern = rule.urlPattern ?? ""
        } else if trimmed != (rule.urlPattern ?? "") {
            model.updateDictationURLRule(for: app.bundleID, at: index) { $0.urlPattern = trimmed }
        }
    }

    private var promptBinding: Binding<String> {
        Binding(
            get: {
                rule.promptID.flatMap { id in
                    id == DictationModePreset.fitsAppID || Prompt.dictationBuiltIns.contains { $0.id.uuidString == id } ? id : nil
                } ?? ""
            },
            set: { newValue in
                model.updateDictationURLRule(for: app.bundleID, at: index) {
                    $0.promptID = newValue.isEmpty ? nil : newValue
                }
            }
        )
    }

    private var insertionBinding: Binding<DictationInsertionMode?> {
        Binding(
            get: { rule.insertion },
            set: { newValue in
                model.updateDictationURLRule(for: app.bundleID, at: index) { $0.insertion = newValue }
            }
        )
    }
}
