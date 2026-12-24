import SwiftUI
import ParolaCore

struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var confirmingReset = false

    var body: some View {
        NavigationStack {
            formBody
            .navigationTitle("settings.title")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }

    private var formBody: some View {
        Form {
            transcriptionSection
            if supportsInitialPrompt {
                vocabularySection
            }
            workflowsSection
            intelligenceSection
            appearanceSection
            crashReportsSection
            aboutSection
        }
        .tint(DS.Color.accentFill)
    }

    private var transcriptionSection: some View {
        @Bindable var settings = model.settings
        let onDevice = model.availableModels.filter(\.isInstalled)
        let toDownload = model.availableModels.filter { !$0.isInstalled }
        return Section {
            Picker("settings.model", selection: $settings.modelName) {
                if !onDevice.isEmpty {
                    Section("On This Device") {
                        ForEach(onDevice) { Text($0.label).tag($0.name) }
                    }
                }
                if !toDownload.isEmpty {
                    Section("Available to Download") {
                        ForEach(toDownload) { Text($0.label).tag($0.name) }
                    }
                }
            }
            .onChange(of: settings.modelName) {
                if !supportsTranslate { settings.translate = false }
            }
            NavigationLink {
                ModelManagerView()
                    .environment(model)
            } label: {
                LabeledContent {
                    Text("\(onDevice.count) of \(model.availableModels.count)")
                } label: {
                    Text("settings.modelsOnDevice")
                }
            }
            if isEnglishOnlyModel {
                HStack {
                    Text("settings.language")
                    Spacer()
                    Text("English").foregroundStyle(.secondary)
                    Image(systemName: "lock.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                NavigationLink {
                    LanguagePicker(selection: $settings.language, compact: false)
                        .navigationTitle(Text("language.choose"))
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    HStack {
                        Text("settings.language")
                        Spacer()
                        Text(LanguageCatalog.label(for: settings.language))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(modelsForTheLanguage) { variant in
                Button { settings.modelName = variant.id } label: {
                    LabeledContent {
                        if !isInstalled(variant.id) { Text(AppFormat.byteSize(variant.sizeBytes)) }
                    } label: {
                        Text("Use \(variant.displayName)").foregroundStyle(DS.Color.accentInk)
                    }
                }
            }
            if supportsTranslate {
                Toggle("settings.translate", isOn: $settings.translate)
            }
            Toggle("settings.wordTimestamps", isOn: $settings.wordTimestamps)
        } header: {
            Text("Transcription")
        } footer: {
            if let recordingModel {
                Text("This model can't record. Recordings use \(AppModel.modelLabel(recordingModel)).")
            }
            if isEnglishOnlyModel {
                Text("This model is English-only. Pick a multilingual model to transcribe other languages.")
            } else if let language = settings.language, !capabilities.supportedLanguages.allows(language) {
                Text("\(AppModel.modelLabel(settings.modelName)) can't transcribe \(LanguageDisplay.midSentenceName(for: language) ?? language). Pick another model.")
            } else {
                Text("settings.wordTimestamps.footer")
            }
        }
    }

    private var appearanceSection: some View {
        @Bindable var settings = model.settings
        return Section {
            Picker("Appearance", selection: $settings.appearance) {
                ForEach(AppTheme.allCases) { theme in
                    Text(theme.label).tag(theme)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Appearance")
        }
    }

    @ViewBuilder
    private var intelligenceSection: some View {
        @Bindable var settings = model.settings
        if model.intelligence.isOffered {
            Section {
                Toggle("Write a title and summary with Apple Intelligence", isOn: $settings.generatesCardMetadata)
            } footer: {
                if let note = model.intelligence.note {
                    Text(verbatim: note)
                } else {
                    Text("Adds a short title and a one-line summary to a transcript once it’s done. It runs on this device and needs Apple Intelligence.")
                }
            }
        } else {
            Section {
                Text(isPad ? "Summaries, prompts and chat need Apple Intelligence, which this iPad doesn't have." : "Summaries, prompts and chat need Apple Intelligence, which this iPhone doesn't have.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } header: {
                Text(verbatim: "Apple Intelligence")
            }
        }
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private var vocabularySection: some View {
        @Bindable var settings = model.settings
        return Section("settings.vocabulary.title") {
            TextField(
                "settings.vocabulary.placeholder",
                text: $settings.initialPrompt,
                axis: .vertical
            )
            .lineLimit(2...5)
        }
    }

    private func rulesValue(_ count: Int) -> Text {
        count == 0 ? Text("Off") : Text("\(count) on")
    }

    private var workflowsSection: some View {
        Section {
            NavigationLink {
                WordsSettings()
                    .environment(model)
                    .navigationTitle("Words")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                LabeledContent {
                    rulesValue(model.listedWordRules.filter(\.enabled).count)
                } label: {
                    SettingsRowLabel(
                        title: "Words", symbol: "character.book.closed",
                        tint: DS.KindTile.foot(of: .audio)
                    )
                }
            }
            NavigationLink {
                IgnoredSegmentsSettings()
                    .environment(model)
                    .navigationTitle("Ignored Phrases")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                LabeledContent {
                    rulesValue(model.ignoredSegmentRules.filter(\.enabled).count)
                } label: {
                    SettingsRowLabel(
                        title: "Ignored Phrases", symbol: "line.3.horizontal.decrease.circle",
                        tint: DS.KindTile.foot(of: .audio)
                    )
                }
            }
            if KeyboardSupport.isIncluded {
                NavigationLink {
                    SnippetSettings()
                        .environment(model)
                        .navigationTitle("Snippets")
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    LabeledContent {
                        rulesValue(model.snippets.filter(\.enabled).count)
                    } label: {
                        SettingsRowLabel(
                            title: "Snippets", symbol: "text.badge.plus",
                            tint: DS.KindTile.foot(of: .audio)
                        )
                    }
                }
            }
            NavigationLink {
                AutoExportSettings()
                    .environment(model)
                    .navigationTitle("Auto-Export")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                LabeledContent {
                    rulesValue(model.autoExportRules.filter(\.enabled).count)
                } label: {
                    SettingsRowLabel(title: "Auto-Export", symbol: "arrow.up.doc", tint: DS.Color.accentFill)
                }
            }
        } header: {
            Text("After Transcribing")
        }
    }

    private var aboutSection: some View {
        Section {
            HStack(spacing: 14) {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(DS.Color.brand)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Parola")
                        .font(.headline)
                    Text("On-device speech to text")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)

            LabeledContent("Version", value: appVersion)
            Link("Privacy Policy", destination: SupportLinks.privacy)
            NavigationLink("Acknowledgements") {
                AcknowledgementsView()
                    .navigationTitle("Acknowledgements")
                    .navigationBarTitleDisplayMode(.inline)
            }
            Button { confirmingReset = true } label: {
                Text("settings.showWelcomeAgain").foregroundStyle(DS.Color.accentInk)
            }
            .confirmationDialog(
                Text("settings.showWelcomeAgain.confirm"),
                isPresented: $confirmingReset,
                titleVisibility: .visible
            ) {
                Button("Show Now", role: .none) {
                    model.settings.onboardingComplete = false
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Parola shows them right away.")
            }
        } header: {
            Text("About")
        } footer: {
            Text(isPad ? "Your recordings and transcripts are kept on this iPad. Deleting Parola deletes them too." : "Your recordings and transcripts are kept on this iPhone. Deleting Parola deletes them too.")
        }
    }

    private var crashReportsSection: some View {
        @Bindable var settings = model.settings
        return Section {
            Toggle("Offer crash reports", isOn: $settings.offerCrashReports)
        } footer: {
            Text("After a crash, Parola asks before sharing anything.")
        }
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }

    private var capabilities: EngineCapabilities {
        ModelCatalog.staticCapabilities(forID: model.settings.modelName)
            ?? .whisperKitDefaults
    }

    private var isEnglishOnlyModel: Bool {
        capabilities.supportedLanguages.isEnglishOnly
    }

    /// The model recordings run on when the picked one can't.
    private var recordingModel: String? {
        let id = model.settings.takeModel(isInstalled: isInstalled)
        return id == model.settings.modelName ? nil : id
    }

    /// Models that know the chosen language when the picked one doesn't; an English-only model keeps the choice made before it.
    private var modelsForTheLanguage: [ModelVariant] {
        guard let language = model.settings.language else { return [] }
        return ModelCatalog.dictationVariants(
            insteadOf: model.settings.modelName, language: language, isInstalled: isInstalled
        )
        .filter { variant in model.availableModels.contains { $0.name == variant.id } }
    }

    private func isInstalled(_ id: String) -> Bool {
        model.availableModels.contains { $0.name == id && $0.isInstalled }
    }

    private var supportsTranslate: Bool { capabilities.supportsTranslate }
    private var supportsInitialPrompt: Bool { capabilities.supportsInitialPrompt }
}

private struct SettingsRowLabel: View {
    let title: LocalizedStringKey
    let symbol: String
    let tint: Color

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 29, height: 29)
                .background(RoundedRectangle(cornerRadius: DS.Radius.settingsTile, style: .continuous).fill(tint))
        }
        .foregroundStyle(.primary)
    }
}
