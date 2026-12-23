import SwiftUI
import ParolaCore

/// A service being edited, with the key the user typed but hasn't saved.
struct AIServiceDraft: Identifiable {
    var service: AIServiceConfig
    var isNew: Bool
    var apiKey: String = ""

    var id: UUID { service.id }
}

/// An action held back until the "transcripts leave this Mac" notice is accepted.
struct PendingRemoteAIAction: Identifiable {
    enum Kind {
        case save(AIServiceConfig, apiKey: String)
        case select(LanguageModelProviderChoice, LanguageModelTask)
    }

    let id = UUID()
    let kind: Kind
    let serviceName: String
}

struct AIServicesPane: View {
    @Environment(AppModel.self) private var model
    @State private var editing: AIServiceDraft?
    @State private var pendingRemote: PendingRemoteAIAction?
    @State private var onDevice: LanguageModelFactory.OnDeviceAvailability?
    @State private var results: [UUID: AIServiceTestResult] = [:]
    @State private var testing: Set<UUID> = []

    var body: some View {
        SettingsForm {
            privacySection
            onDeviceSection
            servicesSection
            useForSection
            SettingHelper(text: "Apple Intelligence and the models you download here work on this Mac. Your services get the text of the transcript.")
            ResetPaneButton(scope: .aiServices)
        }
        .task {
            model.localModels.readIncomplete()
            onDevice = await LanguageModelFactory.onDeviceAvailability()
        }
        .sheet(item: $editing) { draft in
            AIServiceEditor(
                draft: draft,
                onSave: { saved, key in save(saved, apiKey: key) },
                onCancel: { editing = nil }
            )
            .environment(model)
        }
        .sheet(item: $pendingRemote) { action in
            RemoteAIAcknowledgementSheet(
                serviceName: action.serviceName,
                onAccept: { accept(action) },
                onCancel: { pendingRemote = nil }
            )
        }
    }

    // MARK: - Privacy

    private var privacySection: some View {
        @Bindable var settings = model.settings
        let policy = model.managedConfiguration.policyDisablesCloudLLM
        return SettingsSection {
            SettingToggle(
                "Keep AI on this Mac",
                description: policy ? "Your organization keeps AI on this Mac." : "Never send transcripts to an online service.",
                isOn: policy ? .constant(true) : $settings.userPrivacyMode
            )
            .disabled(policy)
            .axLeaf("Privacy.Toggle.PrivacyMode")
            if model.allowsRemoteAIServices {
                OnlinePersonalDataToggle(
                    leaf: "Privacy.Toggle.HidePersonalData", settings: model.settings, isManaged: PersonalDataHider(model).isOnlineManaged,
                    description: "Replaces names, numbers and addresses before the text goes out, and puts them back in the answer on this Mac. Some can be missed. The audio of a file transcribed online goes out as it is, with every voice; your vocabulary stays here. Choose what to hide in Export Presets."
                )
            }
        }
    }

    // MARK: - On device

    private var onDeviceSection: some View {
        SettingsSection {
            SettingRow("Apple Intelligence", descriptionVerbatim: onDeviceStatus) {
                Image(systemName: onDevice?.isAvailable == true ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(onDevice?.isAvailable == true ? DS.Palette.success : DS.Color.secondaryText)
                    .axLeaf("AIServices.Row.onDevice")
            }
            ForEach(model.localModels.listed) { local in
                LocalModelRow(local: local, models: model.localModels)
            }
        }
    }

    private var onDeviceStatus: String {
        guard let onDevice else { return String(localized: "Checking…") }
        return onDevice.reason.map { FailureText.reason($0) } ?? String(localized: "Ready")
    }

    // MARK: - Configured services

    private var servicesSection: some View {
        Section {
            servicesList
            HStack {
                addMenu
                Spacer()
            }
        } header: {
            Text("Your services")
        }
    }

    private var servicesList: some View {
        Group {
            let services = model.listedAIServices
            if services.isEmpty {
                InlineEmptyText("No services yet", example: "Add one if you have an account with OpenAI, Anthropic or another service.")
            } else {
                ForEach(Array(services.enumerated()), id: \.element.id) { position, service in
                    AIServiceRow(
                        service: service,
                        isPaused: model.aiServicePaused(service),
                        result: results[service.id],
                        isTesting: testing.contains(service.id),
                        onEdit: { editing = AIServiceDraft(service: service, isNew: false) },
                        onTest: { test(service) },
                        onRemove: {
                            results[service.id] = nil
                            model.removeAIService(id: service.id)
                        }
                    )
                }
            }
        }
    }

    // MARK: - Add

    private var addMenu: some View {
        Menu("Add Service") { addMenuItems }
            .fixedSize()
            // Hosted in this pane, the Menu's own AXMenuButton comes out unnamed; the stand-in carries the title.
            .accessibilityRepresentation { Menu("Add Service") { addMenuItems } }
            .axLeaf("AIServices.Menu.Add")
    }

    private var addMenuItems: some View {
        Group {
            ForEach(hostedKinds, id: \.self) { kind in kindButton(kind) }
            ForEach(model.addableAIServicePresets.filter { !$0.isLocal }, id: \.self) { preset in presetButton(preset) }
            Divider()
            ForEach(localKinds, id: \.self) { kind in kindButton(kind) }
            ForEach(model.addableAIServicePresets.filter(\.isLocal), id: \.self) { preset in presetButton(preset) }
            ForEach(customKinds, id: \.self) { kind in kindButton(kind) }
        }
    }

    private var hostedKinds: [AIServiceConfig.Kind] {
        model.addableAIServiceKinds.filter { [.openAI, .anthropic, .groq, .cerebras].contains($0) }
    }

    private var localKinds: [AIServiceConfig.Kind] {
        model.addableAIServiceKinds.filter { $0 == .ollama }
    }

    private var customKinds: [AIServiceConfig.Kind] {
        model.addableAIServiceKinds.filter { $0 == .custom }
    }

    private func kindButton(_ kind: AIServiceConfig.Kind) -> some View {
        Button { add(kind) } label: {
            Label(kind.displayName, systemImage: configured(kind) == nil ? kind.symbol : "checkmark")
                .labelStyle(.titleAndIcon)
        }
        .axLeaf("AIServices.Add.\(kind.rawValue)")
    }

    private func presetButton(_ preset: AIServicePreset) -> some View {
        Button { add(preset) } label: {
            Label {
                Text(verbatim: preset.name)
            } icon: {
                Image(systemName: configured(preset) == nil ? preset.symbol : "checkmark")
            }
            .labelStyle(.titleAndIcon)
        }
        .axLeaf("AIServices.Add.\(preset.rawValue)")
    }

    /// A kind's own row. A custom endpoint's row is the one no preset claims.
    private func configured(_ kind: AIServiceConfig.Kind) -> AIServiceConfig? {
        model.listedAIServices.first { $0.kind == kind && $0.preset == nil }
    }

    private func configured(_ preset: AIServicePreset) -> AIServiceConfig? {
        model.listedAIServices.first { $0.preset == preset }
    }

    /// One service per tile: a tile whose service is already configured opens that row instead of
    /// adding a second one.
    private func add(_ kind: AIServiceConfig.Kind) {
        if let existing = configured(kind) {
            editing = AIServiceDraft(service: existing, isNew: false)
            return
        }
        editing = AIServiceDraft(
            service: AIServiceConfig(
                kind: kind,
                name: kind.displayName,
                endpoint: kind == .ollama ? AIServiceConfig.defaultOllamaEndpoint : nil,
                model: kind.defaultModel
            ),
            isNew: true
        )
    }

    private func add(_ preset: AIServicePreset) {
        if let existing = configured(preset) {
            editing = AIServiceDraft(service: existing, isNew: false)
            return
        }
        editing = AIServiceDraft(service: preset.makeService(), isNew: true)
    }

    // MARK: - Use for

    private var useForSection: some View {
        SettingsSection("Which AI does what") {
            ForEach(Array(LanguageModelTask.allCases.enumerated()), id: \.element) { position, task in
                SettingRow(
                    AIServicesPane.taskTitle(task),
                    description: AIServicesPane.taskDescription(task, onDevice: model.resolvedLanguageModelChoice(for: task) == .onDevice)
                ) {
                    Picker("", selection: binding(for: task)) {
                        Text("Apple Intelligence").tag(LanguageModelProviderChoice.onDevice)
                        ForEach(model.localModels.installedModels) { local in
                            Text(verbatim: local.displayName).tag(LanguageModelProviderChoice.localModel(id: local.id))
                        }
                        ForEach(model.visibleAIServices) { service in
                            Text(verbatim: service.name).tag(service.choice)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 200, alignment: .trailing)
                    .axLeaf("AIServices.Picker.\(task.rawValue)")
                }
            }
        }
    }

    static func taskTitle(_ task: LanguageModelTask) -> LocalizedStringKey {
        switch task {
        case .summary: return "Summary"
        case .cardMetadata: return "Titles and card summaries"
        case .chat: return "Chat"
        case .prompts: return "Transcript menu prompts"
        case .dictationCleanup: return "Dictation cleanup"
        case .translation: return "Translation"
        case .libraryQuestions: return "Library questions"
        }
    }

    static func taskDescription(_ task: LanguageModelTask, onDevice: Bool) -> LocalizedStringKey? {
        switch task {
        case .libraryQuestions where onDevice:
            "Apple Intelligence is good at a single fact. For questions across several recordings, choose a larger model."
        case .libraryQuestions: "Questions about your whole library. A service gets the passages each one needs."
        case .dictationCleanup: "Edit by voice and Ask by voice send it the text you select."
        case .summary, .cardMetadata, .chat, .prompts, .translation: nil
        }
    }

    private func binding(for task: LanguageModelTask) -> Binding<LanguageModelProviderChoice> {
        Binding(
            get: { model.resolvedLanguageModelChoice(for: task) },
            set: { choice in
                guard model.needsRemoteAIAcknowledgement(for: choice) else {
                    model.setLanguageModel(choice, for: task)
                    return
                }
                pendingRemote = PendingRemoteAIAction(
                    kind: .select(choice, task),
                    serviceName: model.aiService(for: choice)?.name ?? ""
                )
            }
        )
    }

    // MARK: - Actions

    private func save(_ service: AIServiceConfig, apiKey: String) {
        editing = nil
        guard model.needsRemoteAIAcknowledgement(for: service.choice) else {
            Task { await model.saveAIService(service, apiKey: apiKey) }
            return
        }
        pendingRemote = PendingRemoteAIAction(
            kind: .save(service, apiKey: apiKey),
            serviceName: service.name
        )
    }

    private func accept(_ action: PendingRemoteAIAction) {
        model.acknowledgeRemoteAI()
        pendingRemote = nil
        switch action.kind {
        case .save(let service, let apiKey):
            Task { await model.saveAIService(service, apiKey: apiKey) }
        case .select(let choice, let task):
            model.setLanguageModel(choice, for: task)
        }
    }

    private func test(_ service: AIServiceConfig) {
        testing.insert(service.id)
        Task {
            let result = await model.testAIService(service, apiKey: nil)
            results[service.id] = result
            testing.remove(service.id)
        }
    }
}

// MARK: - A model on this Mac

/// A model Parola downloads: its download and progress until it is on disk, then a way to delete it.
private struct LocalModelRow: View {
    let local: LocalLanguageModel
    let models: LocalLanguageModels
    @State private var confirmsDelete = false

    var body: some View {
        if let download = models.lane.download(local.id) {
            VStack(alignment: .leading, spacing: DS.Spacing.tight) {
                Text(verbatim: local.displayName)
                DownloadProgress(download: download, lane: models.lane, leaf: "AIServices.Local.\(slug)")
            }
        } else {
            SettingRow(titleVerbatim: local.displayName, descriptionVerbatim: status) {
                trailing
            }
            .confirmationDialog("Delete \(local.displayName)?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Delete from Disk", role: .destructive) { models.delete(local) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This will remove \(AppFormat.byteSize(local.sizeBytes)) from disk. You can re-download it later.")
            }
        }
    }

    private var slug: String { local.id.replacingOccurrences(of: ".", with: "") }

    private var status: String {
        if let failure = models.failures[local.id] { return failure }
        if let stopped { return stopped }
        guard models.isInstalled(local.id) || models.deleting.contains(local.id) else {
            return String(localized: "Answers on this Mac, nothing leaves it. \(AppFormat.byteSize(local.sizeBytes)) to download.")
        }
        return String(localized: "Downloaded. Answers on this Mac, nothing leaves it.")
    }

    private var stopped: String? {
        guard let here = models.incomplete[local.id], !models.deleting.contains(local.id) else { return nil }
        return here.reason == .interrupted ? DownloadText.stopped(at: here.heldBytes, of: local.sizeBytes) : DownloadText.repairNote(here.reason)
    }

    @ViewBuilder
    private var trailing: some View {
        if models.deleting.contains(local.id) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Deleting…")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
            }
        } else if models.isInstalled(local.id) {
            Button(role: .destructive) { confirmsDelete = true } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete this model from disk")
            .accessibilityLabel("Delete \(local.displayName)")
            .axLeaf("AIServices.Local.\(slug).Delete")
        } else {
            if stopped != nil {
                Button { models.delete(local) } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(DS.Color.secondaryText)
                .help("Delete what has come down so far")
                .accessibilityLabel("Delete the unfinished download of \(local.displayName)")
                .axLeaf("AIServices.Local.\(slug).DeleteUnfinished")
            }
            Button { models.download(local) } label: {
                switch models.incomplete[local.id]?.reason {
                case .interrupted: Text("Resume")
                case .damaged: Text("Repair")
                case .outdated: Text("Update")
                case nil: Label("Download", systemImage: "arrow.down")
                }
            }
            .axLeaf("AIServices.Local.\(slug).Download")
        }
    }
}

// MARK: - Row

private struct AIServiceRow: View {
    let service: AIServiceConfig
    let isPaused: Bool
    let result: AIServiceTestResult?
    let isTesting: Bool
    let onEdit: () -> Void
    let onTest: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                header
                if service.isManaged {
                    Text("Set up by your organization.")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .axLeaf(leaf("Label.Managed"))
                }
                if isPaused {
                    Text("Not used while AI stays on this Mac.")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .axLeaf(leaf("Label.Paused"))
                }
                if let result {
                    AIServiceTestLabel(result: result)
                        .axLeaf(leaf("Label.TestResult"))
                }
            }
        }
    }

    private func leaf(_ suffix: String) -> String {
        "AIServices.Row.\(service.axSlug).\(suffix)"
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: service.kind.symbol)
                .foregroundStyle(DS.Color.accent)
                .frame(width: 20)
                .opacity(isPaused ? 0.5 : 1)
                // On the icon, not the row: an identifier on a container propagates to every
                // control inside it, and each button here carries its own.
                .axLeaf("AIServices.Row.\(service.axSlug)")
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: service.name)
                    .font(DS.Font.bodyStrong)
                    .foregroundStyle(DS.Color.primaryText)
                Text(verbatim: subtitle)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .opacity(isPaused ? 0.5 : 1)
            Spacer(minLength: 8)
            if isTesting { ProgressView().controlSize(.small) }
            Button("Test", action: onTest)
                .disabled(isTesting || isPaused)
                .axLeaf(leaf("Button.Test"))
            Button("Edit…", action: onEdit)
                .axLeaf(leaf("Button.Edit"))
            if service.isManaged {
                // Keeps Edit… where the other rows have it.
                Image(systemName: "trash").hidden()
            } else {
                Button(role: .destructive, action: onRemove) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .axLeaf(leaf("Button.Remove"))
            }
        }
    }

    private var subtitle: String {
        var parts = [service.model.isEmpty ? String(localized: "No model") : service.model]
        if service.kind.usesEndpoint, let endpoint = service.endpoint {
            parts.append(endpoint.absoluteString)
        }
        if service.wantsKey {
            parts.append(service.hasKey ? String(localized: "Key saved") : String(localized: "No key"))
        }
        return parts.joined(separator: " · ")
    }
}

/// Shared by the row and the editor so a Test reads the same in both places.
struct AIServiceTestLabel: View {
    let result: AIServiceTestResult

    var body: some View {
        Label {
            Text(verbatim: text)
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: result.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(result.ok ? DS.Palette.success : DS.Palette.warning)
        }
    }

    private var text: String {
        guard result.ok else { return result.message }
        return "\(result.message) · \(result.milliseconds) ms"
    }
}
