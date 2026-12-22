import SwiftUI
import ParolaCore

struct TranslationPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        return SettingsForm {
            SettingsSection("After transcribing") {
                SettingRow("Translate new transcripts",
                           description: "The transcript opens right away and the translation fills in. A watched folder can choose otherwise in its options.") {
                    Toggle("", isOn: $settings.autoTranslate).labelsHidden()
                        .axLeaf("Translation.Toggle.AutoTranslate")
                }
                if model.settings.autoTranslate {
                    SettingRow("Translate into", description: "A transcript already in this language, or in an unknown one, is left as it is.") {
                        Picker("", selection: $settings.autoTranslateTarget) {
                            ForEach(targets, id: \.code) { target in
                                Text(verbatim: target.name).tag(target.code)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 200, alignment: .trailing)
                        .axLeaf("Translation.Picker.AutoTarget")
                    }
                    SettingRow("Translate") {
                        VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                            ForEach(AutoTranslateTake.allCases, id: \.self) { take in
                                Toggle(Self.title(of: take), isOn: takeBinding(take))
                                    .toggleStyle(.checkbox)
                                    .axLeaf("Translation.Toggle.Take.\(take.rawValue)")
                            }
                        }
                    }
                    if model.aiEnabled {
                        SettingRow("Translate with", description: engineDescription) {
                            Picker("", selection: engineBinding) {
                                Text("Apple Translation").tag(AutoTranslateEngine.apple)
                                Text("AI service").tag(AutoTranslateEngine.ai)
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(width: 200, alignment: .trailing)
                            .axLeaf("Translation.Picker.AutoEngine")
                        }
                    }
                }
                SettingRow("Show translations side by side",
                           description: "Off puts the translation under each segment instead of beside it.") {
                    Toggle("", isOn: $settings.translationSideBySide).labelsHidden()
                        .axLeaf("Translation.Toggle.SideBySide")
                }
            }
            SettingHelper(text: "A finished transcript is translated with Apple Translation, on your Mac, into any language it offers.")
            if model.settings.autoTranslate {
                AutoTranslateRulesSection(languages: targets)
                SettingHelper(text: "A transcript in a language with a rule follows the rule. Every other language goes into the one picked above.")
            }
            Section {
                SettingRow("Translate to English by default",
                           description: "Applies to new file, mic, batch, and YouTube transcriptions. Live captions has its own toggle; dictation always keeps the spoken language.") {
                    Toggle("", isOn: $settings.translate).labelsHidden()
                        .axLeaf("Translation.Toggle.TranslateByDefault")
                }
            } header: {
                Text("While transcribing")
            } footer: {
                VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                    if let warning = model.translateMismatchWarning {
                        SettingsWarning(warning)
                            .axLeaf("Translation.Label.TranslateWarning")
                    }
                    Text("Whisper translates from the detected source language into English. Only multilingual Whisper models can translate.")
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            ResetPaneButton(scope: .translation)
        }
        .task { _ = await model.translationCoordinator.supportedTargets() }
    }

    private var targets: [(code: String, name: String)] {
        let codes = model.translationCoordinator.knownTargets ?? SupportedLanguages.codes
        let withChosen = codes.contains(model.settings.autoTranslateTarget) ? codes : codes + [model.settings.autoTranslateTarget]
        return TranslationTargets.named(from: withChosen, excluding: nil)
    }

    private var engineDescription: LocalizedStringKey {
        guard model.settings.autoTranslateEngine == .ai else { return "On your Mac. A language pair that isn't on this Mac yet is only downloaded when you ask." }
        let name = model.languageModelServiceName(for: model.resolvedLanguageModelChoice(for: .translation))
        return name.map { "Uses \($0), the service picked for Translation in AI Services." }
            ?? "Uses Apple Intelligence until you pick a service for Translation in AI Services."
    }

    private var engineBinding: Binding<AutoTranslateEngine> {
        Binding(get: { model.settings.autoTranslateEngine }, set: { model.settings.autoTranslateEngine = $0 })
    }

    private func takeBinding(_ take: AutoTranslateTake) -> Binding<Bool> {
        Binding(
            get: { model.settings.autoTranslateTakes.contains(take) },
            set: { isOn in
                var takes = model.settings.autoTranslateTakes
                if isOn { takes.insert(take) } else { takes.remove(take) }
                model.settings.autoTranslateTakes = takes
            }
        )
    }

    static func title(of take: AutoTranslateTake) -> LocalizedStringKey {
        switch take {
        case .files: "Files and links"
        case .meetings: "Meetings"
        case .recordings: "Recordings"
        case .watchedFolders: "Watched folders"
        case .batch: "Queue"
        }
    }
}

/// A spoken language that goes into its own language, or stays as it is, instead of the one Translate Into picks.
private struct AutoTranslateRulesSection: View {
    let languages: [(code: String, name: String)]

    @Environment(AppModel.self) private var model
    @State private var selection: AutoTranslateRule.ID?

    var body: some View {
        let rules = model.settings.autoTranslateRules.sorted { name(of: $0.source).localizedStandardCompare(name(of: $1.source)) == .orderedAscending }
        let unruled = languages.filter { language in !rules.contains { $0.source == language.code } }
        return Section {
            if rules.isEmpty {
                InlineEmptyText("No rules yet", example: "For example, Spanish goes into English and French stays as it is.")
            } else {
                RuleListRows(
                    rules, selection: $selection, leaf: "Translation.Rule", label: { name(of: $0.source) },
                    removeLabel: "Remove Rule", onRemove: remove
                ) { rule in
                    SettingRow(titleVerbatim: name(of: rule.source)) {
                        Picker("", selection: target(of: rule.source)) {
                            Text("Don't Translate").tag(String?.none)
                            ForEach(languages.filter { $0.code != rule.source }, id: \.code) { language in
                                Text(verbatim: language.name).tag(Optional(language.code))
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 200, alignment: .trailing)
                        .accessibilityLabel("Translate into")
                        .axLeaf("Translation.Picker.RuleTarget")
                    }
                }
            }
            RuleListBar(
                leafPrefix: "Translation.Rules", addLabel: "Add Rule", removeLabel: "Remove Rule",
                canRemove: rules.contains { $0.id == selection },
                addMenu: {
                    ForEach(unruled, id: \.code) { language in
                        Button(language.name) { add(language.code) }
                    }
                },
                onRemove: { if let selection { remove(selection) } }
            )
        } header: {
            Text("By spoken language")
        }
    }

    private func name(of code: String) -> String {
        SupportedLanguages.displayName(for: code)
    }

    /// A new rule starts where the transcript would have gone without it.
    private func add(_ source: String) {
        let target = InstalledPairTranslator.sameLanguage(source, model.settings.autoTranslateTarget) ? nil : model.settings.autoTranslateTarget
        model.settings.autoTranslateRules.append(AutoTranslateRule(source: source, target: target))
        selection = source
    }

    private func remove(_ source: AutoTranslateRule.ID) {
        model.settings.autoTranslateRules.removeAll { $0.source == source }
        if selection == source { selection = nil }
    }

    private func target(of source: String) -> Binding<String?> {
        Binding(
            get: { model.settings.autoTranslateRules.first { $0.source == source }?.target },
            set: { target in
                var rules = model.settings.autoTranslateRules
                guard let index = rules.firstIndex(where: { $0.source == source }) else { return }
                rules[index].target = target
                model.settings.autoTranslateRules = rules
            }
        )
    }
}
