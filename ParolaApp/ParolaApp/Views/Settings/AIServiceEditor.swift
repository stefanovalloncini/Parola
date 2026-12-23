import SwiftUI
import ParolaCore

struct AIServiceEditor: View {
    @Environment(AppModel.self) private var model
    @State private var service: AIServiceConfig
    @State private var apiKey: String = ""
    @State private var endpointText: String
    @State private var ollamaModels: [String] = []
    @State private var ollamaReachable = true
    @State private var serverModels: [String] = []
    @State private var result: AIServiceTestResult?
    @State private var isTesting = false
    private let isNew: Bool
    let onSave: (AIServiceConfig, String) -> Void
    let onCancel: () -> Void

    init(
        draft: AIServiceDraft,
        onSave: @escaping (AIServiceConfig, String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        _service = State(initialValue: draft.service)
        _apiKey = State(initialValue: draft.apiKey)
        _endpointText = State(initialValue: draft.service.endpoint?.absoluteString ?? "")
        self.isNew = draft.isNew
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        SheetFrame(
            titleVerbatim: service.preset?.name ?? service.kind.displayName,
            onClose: onCancel
        ) {
            Form {
                detailsSection
                    .disabled(service.isManaged)
                if service.isManaged { SettingHelper(text: "Set up by your organization.") }
                if service.kind == .custom {
                    transcriptionSection
                        .disabled(service.isManaged)
                }
                if service.kind != .ollama { keySection }
                testSection
            }
            .formStyle(.grouped)
        } footer: {
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .sheetSecondaryAction()
                    .keyboardShortcut(.cancelAction)
                    .axLeaf("AIServices.Button.Cancel")
                Button("Save") { onSave(saved(), apiKey) }
                    .sheetPrimaryAction()
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
                    .axLeaf("AIServices.Button.Save")
            }
        }
        .sheetSize(width: 560, minHeight: 380, maxHeight: 620)
        .footerHasCancel()
        .task(id: endpointText) { await reloadOllamaModels() }
        .task(id: ServerModelsTrigger(endpoint: endpointText, key: apiKey)) { await reloadServerModels() }
    }

    // MARK: - Sections

    private var detailsSection: some View {
        SettingsSection("Service") {
            SettingRow("Name", description: "What this service is called in the pickers.") {
                TextField("", text: $service.name)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .axLeaf("AIServices.TextField.Name")
            }
            if service.kind.usesEndpoint {
                SettingRow("Endpoint", descriptionVerbatim: endpointHelp) {
                    TextField("", text: $endpointText, prompt: Text(verbatim: AIServiceConfig.defaultOllamaEndpoint.absoluteString))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .axLeaf("AIServices.TextField.Endpoint")
                }
            }
            SettingRow("Model", descriptionVerbatim: modelHelp) {
                modelField
            }
        }
    }

    @ViewBuilder
    private var modelField: some View {
        if service.kind == .ollama && !ollamaOptions.isEmpty {
            Picker("", selection: $service.model) {
                ForEach(ollamaOptions, id: \.self) { name in
                    Text(verbatim: ollamaModels.contains(name) ? name : notInstalled(name)).tag(name)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 240, alignment: .trailing)
            .axLeaf("AIServices.Picker.OllamaModel")
        } else {
            HStack(spacing: 4) {
                TextField("", text: $service.model, prompt: Text(verbatim: service.kind.defaultModel))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: serverModels.isEmpty ? 240 : 208)
                    .axLeaf("AIServices.TextField.Model")
                if !serverModels.isEmpty { serverModelsMenu }
            }
        }
    }

    private var serverModelsMenu: some View {
        Menu {
            Picker("Models on this server", selection: $service.model) {
                ForEach(serverModels, id: \.self) { name in
                    Text(verbatim: name).tag(name)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "chevron.up.chevron.down")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Models on this server")
        .axLeaf("AIServices.Menu.Models")
    }

    private struct ServerModelsTrigger: Hashable {
        let endpoint: String
        let key: String
    }

    private var transcriptionSection: some View {
        SettingsSection("Transcription") {
            SettingRow(
                "Transcription model",
                description: "The model name the service expects for /audio/transcriptions. Leave it empty if the service doesn't transcribe."
            ) {
                TextField("", text: transcriptionModelText)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .axLeaf("AIServices.TextField.TranscriptionModel")
            }
            SettingRow("Largest upload", description: "Longer files are sent in parts no larger than this.") {
                Picker("Largest upload", selection: largestUploadMB) {
                    ForEach(AIServiceConfig.largestUploadChoices(including: largestUploadMB.wrappedValue), id: \.self) { megabytes in
                        Text(verbatim: AIServiceConfig.largestUploadLabel(megabytes)).tag(megabytes)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .disabled(transcriptionModelText.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty)
                .axLeaf("AIServices.Picker.LargestUpload")
            }
        }
    }

    private var transcriptionModelText: Binding<String> {
        Binding(get: { service.transcriptionModel ?? "" }, set: { service.transcriptionModel = $0 })
    }

    private var largestUploadMB: Binding<Int> {
        Binding(
            get: { service.largestUploadMB ?? AIServiceConfig.defaultLargestUploadMB },
            set: { service.largestUploadMB = $0 }
        )
    }

    private var keySection: some View {
        SettingsSection("API key") {
            SettingRow("Key", descriptionVerbatim: keyHelp) {
                SecureField("", text: $apiKey, prompt: Text(verbatim: service.kind.apiKeyPlaceholder))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .axLeaf("AIServices.SecureField.APIKey")
            }
        }
    }

    private var testSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button("Test", action: runTest)
                    .sheetButton()
                    .disabled(!canSave || isTesting || isPaused)
                    .axLeaf("AIServices.Button.Test")
                if isTesting { ProgressView().controlSize(.small) }
            }
            if isPaused {
                Text("Not used while AI stays on this Mac.")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .axLeaf("AIServices.Label.Paused")
            }
            if let result {
                AIServiceTestLabel(result: result)
                    .axLeaf("AIServices.Label.TestResult")
            }
        }
    }

    // MARK: - Helpers

    private var endpointHelp: String {
        service.kind == .ollama
            ? String(localized: "Where Ollama listens. Models are read from it.")
            : String(localized: "The base URL of an OpenAI-compatible server, without /chat/completions.")
    }

    private var modelHelp: String {
        if service.kind == .ollama && !ollamaReachable {
            return String(localized: "Ollama isn't answering at that address — type the model name instead.")
        }
        if service.kind == .ollama, let endpoint = parsedEndpoint, LanguageModelProviderChoice.isLoopback(endpoint), saved().choice.isRemote {
            return String(localized: "This model runs on Ollama's servers, not on this Mac.")
        }
        return String(localized: "The model this service answers with.")
    }

    private var keyHelp: String {
        if service.kind == .custom, !service.hasKey, let endpoint = parsedEndpoint,
           LanguageModelProviderChoice.isLoopback(endpoint) {
            return String(localized: "Optional for a server on this Mac. Stored in your keychain.")
        }
        guard service.hasKey else { return String(localized: "Stored in your keychain, never in the settings file.") }
        return String(localized: "Key saved. Type a new one to replace it.")
    }

    private var isPaused: Bool {
        model.aiServicePaused(saved())
    }

    private var canSave: Bool {
        guard !service.name.trimmingCharacters(in: .whitespaces).isEmpty,
              !service.model.trimmingCharacters(in: .whitespaces).isEmpty
        else { return false }
        guard service.kind.usesEndpoint else { return true }
        return parsedEndpoint != nil
    }

    private var parsedEndpoint: URL? {
        let trimmed = endpointText.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: trimmed), url.scheme != nil, url.host() != nil else { return nil }
        return url
    }

    private func saved() -> AIServiceConfig {
        var out = service
        out.name = out.name.trimmingCharacters(in: .whitespaces)
        out.model = out.model.trimmingCharacters(in: .whitespaces)
        out.endpoint = service.kind.usesEndpoint ? parsedEndpoint : nil
        let transcriptionModel = out.transcriptionModel?.trimmingCharacters(in: .whitespaces) ?? ""
        out.transcriptionModel = service.kind == .custom && !transcriptionModel.isEmpty ? transcriptionModel : nil
        return out
    }

    /// The tag list plus the saved model when the server doesn't have it, so an edit never rewrites
    /// a model that was working.
    private var ollamaOptions: [String] {
        let saved = service.model.trimmingCharacters(in: .whitespaces)
        guard !saved.isEmpty, !ollamaModels.contains(saved) else { return ollamaModels }
        return [saved] + ollamaModels
    }

    private func notInstalled(_ name: String) -> String {
        String(localized: "\(name) (not installed)")
    }

    private func reloadOllamaModels() async {
        guard service.kind == .ollama, let endpoint = parsedEndpoint else {
            ollamaModels = []
            return
        }
        // Typed into per keystroke: the task is cancelled on the next one, so only a pause fetches.
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        do {
            let names = try await OllamaCatalog.installedModels(endpoint: endpoint)
            ollamaModels = names
            ollamaReachable = true
            if service.model.trimmingCharacters(in: .whitespaces).isEmpty, let first = names.first {
                service.model = first
            }
        } catch {
            ollamaModels = []
            ollamaReachable = false
        }
    }

    /// Hosted servers are only asked with the user's own key, typed here or already saved; a server
    /// on this Mac needs none. Test mode never reaches out.
    private func reloadServerModels(settle: Duration = .milliseconds(600)) async {
        guard service.kind == .custom, model.mode != .test, let endpoint = parsedEndpoint else {
            serverModels = []
            return
        }
        if settle > .zero {
            try? await Task.sleep(for: settle)
            guard !Task.isCancelled else { return }
        }
        guard let key = await keyForListing(endpoint) else {
            serverModels = []
            return
        }
        serverModels = (try? await OpenAICompatibleCatalog.models(baseURL: endpoint, apiKey: key)) ?? []
    }

    private func keyForListing(_ endpoint: URL) async -> String? {
        let typed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        if let saved = try? await model.apiKeyStore.customEndpointKey(for: endpoint), !saved.isEmpty { return saved }
        return LanguageModelProviderChoice.isLoopback(endpoint) ? "" : nil
    }

    private func runTest() {
        isTesting = true
        let candidate = saved()
        let key = apiKey
        Task {
            result = await model.testAIService(candidate, apiKey: key)
            isTesting = false
            await reloadServerModels(settle: .zero)
        }
    }
}
