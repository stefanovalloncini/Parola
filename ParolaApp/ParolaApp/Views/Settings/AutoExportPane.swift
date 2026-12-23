import SwiftUI
import ParolaCore

struct AutoExportPane: View {
    @Environment(AppModel.self) private var model
    @State private var query = RuleListQuery()
    @State private var selection: AutoExportRule.ID?

    var body: some View {
        @Bindable var settings = model.settings
        let hasFolder = model.settings.autoExportFolder != nil
        let displayed = displayedRules
        return SettingsForm {
            Section {
                if model.autoExportRules.isEmpty {
                    InlineEmptyText("No rules yet", example: "For example, every mp4 you transcribe gets its subtitles as an .srt file next to it.")
                } else if displayed.isEmpty {
                    InlineEmptyText("No matches")
                } else {
                    RuleListRows(
                        displayed, selection: $selection, leaf: "AutoExport.Row",
                        label: { $0.summary(presets: model.exportPresets) },
                        removeLabel: "Remove Rule", onRemove: remove
                    ) { rule in
                        if let binding = binding(for: rule.id) {
                            AutoExportRuleRow(rule: binding, presets: model.exportPresets)
                                // Row state (the extensions draft) must follow the rule, not the slot index.
                                .id(rule.id)
                        }
                    }
                }
                RuleListBar(
                    leafPrefix: "AutoExport", addLabel: "Add Rule", removeLabel: "Remove Rule",
                    canRemove: displayed.contains { $0.id == selection },
                    onAdd: add, onRemove: removeSelected
                )
            } header: {
                if query.showsToolbar(ruleCount: model.autoExportRules.count) {
                    RuleListToolbar(query: $query, placeholder: "Search rules…", leafPrefix: "AutoExport")
                }
            }

            SettingHelper(text: "Each rule writes its files next to the one you transcribed. For recordings and links they go to the folder below.")

            SettingsSection {
                SettingRow(
                    "Auto-Export folder",
                    descriptionVerbatim: model.settings.autoExportFolder.map { ($0.path as NSString).abbreviatingWithTildeInPath }
                        ?? String(localized: "Not chosen yet, so nothing is saved for recordings and links.")
                ) {
                    Button("Choose…") { model.chooseAutoExportFolder() }
                        .axLeaf("AutoExport.Button.ChooseFolder")
                }
                SettingRow(
                    "Also export the recording",
                    description: "Copies the audio of recordings and meetings to this folder."
                ) {
                    extraToggle($settings.autoExportRecording, leaf: "AutoExport.Toggle.Recording", hasFolder: hasFolder)
                }
                SettingRow(
                    "Also export a Parola document",
                    description: "One file with the transcript and its audio, which Parola can open again."
                ) {
                    extraToggle($settings.autoExportDocument, leaf: "AutoExport.Toggle.Document", hasFolder: hasFolder)
                }
                if model.features.isEnabled(.ai) {
                    SettingRow(
                        "Also export the AI summary",
                        description: "As a Markdown file, when it is ready."
                    ) {
                        extraToggle($settings.autoExportSummary, leaf: "AutoExport.Toggle.Summary", hasFolder: hasFolder)
                    }
                }
            }

            if PersonalDataHider(model).isOn, settings.autoExportRecording || settings.autoExportDocument {
                SettingHelper(text: "Personal data is hidden in the presets and the summary. The recording and the Parola document keep every word.")
            }

            ResetPaneButton(scope: .autoExport)
        }
    }

    @ViewBuilder
    private func extraToggle(_ isOn: Binding<Bool>, leaf: String, hasFolder: Bool) -> some View {
        let toggle = Toggle("", isOn: isOn).labelsHidden()
        if hasFolder {
            toggle.axLeaf(leaf)
        } else {
            toggle.disabled(true).help("Choose an Auto-Export folder first.").axLeaf(leaf)
        }
    }

    private var displayedRules: [AutoExportRule] {
        query.arrange(
            model.autoExportRules,
            fields: { [$0.sourceExtensions.sorted().joined(separator: ","), presetNames(for: $0).joined(separator: ",")] },
            isEnabled: \.enabled
        )
    }

    private func add() {
        query.showNewRule()
        let rule = AutoExportRule(
            sourceExtensions: ["mp4"],
            presetIDs: [ExportPreset.builtIn(for: .srt)?.id].compactMap { $0 }
        )
        model.autoExportRules.append(rule)
        selection = rule.id
    }

    private func removeSelected() {
        guard let selection else { return }
        remove(selection)
    }

    private func remove(_ id: AutoExportRule.ID) {
        model.autoExportRules.removeAll { $0.id == id }
        if selection == id { selection = nil }
    }

    // Resolved by id on every access: an index captured at render time can go stale
    // when a row is deleted before a pending write lands.
    private func binding(for id: AutoExportRule.ID) -> Binding<AutoExportRule>? {
        guard let current = model.autoExportRules.first(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { model.autoExportRules.first(where: { $0.id == id }) ?? current },
            set: { newValue in
                guard let idx = model.autoExportRules.firstIndex(where: { $0.id == id }) else { return }
                model.autoExportRules[idx] = newValue
            }
        )
    }

    private func presetNames(for rule: AutoExportRule) -> [String] {
        rule.presetIDs.compactMap { id in model.exportPresets.first { $0.id == id }?.name }
    }
}

private struct AutoExportRuleRow: View {
    @Binding var rule: AutoExportRule
    let presets: [ExportPreset]
    @State private var extensionsText: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("Use this rule", isOn: $rule.enabled).labelsHidden()
                    .axLeaf("AutoExport.Toggle.RuleEnabled")
                Text(rule.summary(presets: presets)).font(DS.Font.bodyStrong)
                Spacer()
            }
            HStack {
                Text("When the file is").font(DS.Font.secondary).foregroundStyle(DS.Color.secondaryText)
                TextField("Any file", text: $extensionsText, prompt: Text("Any file"))
                    .labelsHidden()
                    .ruleRowField(isEmpty: extensionsText.isEmpty)
                    .axLeaf("AutoExport.TextField.Extensions")
                    .onChange(of: extensionsText) { _, new in
                        rule.sourceExtensions = Set(
                            new.split(separator: ",")
                                .map { AutoExportRule.normalizedExtension(String($0)) }
                                .filter { !$0.isEmpty }
                        )
                    }
            }
            HStack(alignment: .top) {
                Text("Write").font(DS.Font.secondary).foregroundStyle(DS.Color.secondaryText)
                ExportPresetChecks(
                    presets: presets,
                    leafPrefix: "AutoExport",
                    isOn: { rule.presetIDs.contains($0) },
                    setOn: { id, isOn in
                        if isOn {
                            guard !rule.presetIDs.contains(id) else { return }
                            rule.presetIDs.append(id)
                        } else {
                            rule.presetIDs.removeAll { $0 == id }
                        }
                    }
                )
            }
            if writesSubtitles {
                Toggle("Add a translated copy of the subtitles", isOn: $rule.addsTranslation)
                    .toggleStyle(.checkbox)
                    .help("When the automatic translation is ready, also writes name.it.srt next to name.srt. Turn on Translate new transcripts in Translation settings.")
                    .axLeaf("AutoExport.Toggle.AddsTranslation")
            }
        }
        .onAppear {
            extensionsText = rule.sourceExtensions.sorted().joined(separator: ", ")
        }
    }
}

private extension AutoExportRuleRow {
    var writesSubtitles: Bool {
        rule.presetIDs.contains { id in
            presets.first { $0.id == id }.map { ExportStyle.style(for: $0.spec.format) == .subtitles } ?? false
        }
    }
}

private extension AutoExportRule {
    func summary(presets: [ExportPreset]) -> String {
        let exts = sourceExtensions.sorted().joined(separator: ", ")
        let names = presetIDs.compactMap { id in presets.first { $0.id == id }?.name }
        let left = exts.isEmpty ? String(localized: "any") : exts
        let right = names.isEmpty ? String(localized: "nothing") : names.joined(separator: ", ")
        return "\(left) → \(right)"
    }
}
