import SwiftUI
import ParolaCore

struct TranslationPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        return SettingsForm {
            SettingsSection("After transcribing") {
                SettingRow("Translate new transcripts",
                           description: "The transcript opens right away and the translation fills in. A watched folder can choose otherwise in its options.") {
                    Toggle("", isOn: $model.autoTranslate).labelsHidden()
                        .axLeaf("Translation.Toggle.AutoTranslate")
                }
                if model.autoTranslate {
                    SettingRow("Translate into", description: "A transcript already in this language, or in an unknown one, is left as it is.") {
                        Picker("", selection: $model.autoTranslateTarget) {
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
                    Toggle("", isOn: $model.translationSideBySide).labelsHidden()
                        .axLeaf("Translation.Toggle.SideBySide")
                }
            }
            SettingHelper(text: "A finished transcript is translated with Apple Translation, on your Mac, into any language it offers.")
            Section {
                SettingRow("Translate to English by default",
                           description: "Applies to new file, mic, batch, and YouTube transcriptions. Live captions has its own toggle; dictation always keeps the spoken language.") {
                    Toggle("", isOn: $model.translate).labelsHidden()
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
        let withChosen = codes.contains(model.autoTranslateTarget) ? codes : codes + [model.autoTranslateTarget]
        return TranslationTargets.named(from: withChosen, excluding: nil)
    }

    private var engineDescription: LocalizedStringKey {
        guard model.autoTranslateEngine == .ai else { return "On your Mac. A language pair that isn't on this Mac yet is only downloaded when you ask." }
        let name = model.aiService(for: model.resolvedLanguageModelChoice(for: .translation))?.name
        return name.map { "Uses \($0), the service picked for Translation in AI Services." }
            ?? "Uses Apple Intelligence until you pick a service for Translation in AI Services."
    }

    private var engineBinding: Binding<AutoTranslateEngine> {
        Binding(get: { model.autoTranslateEngine }, set: { model.autoTranslateEngine = $0 })
    }

    private func takeBinding(_ take: AutoTranslateTake) -> Binding<Bool> {
        Binding(
            get: { model.autoTranslateTakes.contains(take) },
            set: { isOn in
                var takes = model.autoTranslateTakes
                if isOn { takes.insert(take) } else { takes.remove(take) }
                model.autoTranslateTakes = takes
            }
        )
    }

    static func title(of take: AutoTranslateTake) -> LocalizedStringKey {
        switch take {
        case .files: "Files and links"
        case .meetings: "Meetings"
        case .recordings: "Recordings"
        case .watchedFolders: "Watched folders"
        case .batch: "Batch"
        }
    }
}
