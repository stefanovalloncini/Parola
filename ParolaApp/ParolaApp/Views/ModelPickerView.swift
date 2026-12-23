import SwiftUI
import ParolaCore

/// The default model as a native pop-up: the installed models, grouped as the catalog groups them, then the online
/// services a file can be sent to.
struct ModelPickerView: View {
    @Environment(AppModel.self) private var model
    let leaf: String

    var body: some View {
        let groups = installedGroups
        Picker("Default model", selection: selection) {
            ForEach(groups, id: \.0) { category, variants in
                Section(category.title) {
                    ForEach(variants, id: \.id) { variant in
                        Text(verbatim: variant.displayName).tag(variant.id)
                    }
                }
            }
            let services = model.transcriptionServices
            if !services.isEmpty {
                Section("Online services") {
                    ForEach(services) { service in
                        Text(verbatim: service.name).tag(Self.serviceTag + service.id.uuidString)
                    }
                }
            }
            if !groups.contains(where: { $0.1.contains { $0.id == model.settings.selectedModel } }) {
                Text(verbatim: currentLabel).tag(model.settings.selectedModel)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .fixedSize()
        .help("Default model. Installed models only.")
        .task { model.refreshModelList() }
        .axLeaf(leaf)
    }

    /// A service's tag can't be taken for a model id: no model's id starts this way.
    static let serviceTag = "online-service:"

    private var selection: Binding<String> {
        Binding(
            get: { model.fileTranscriptionService.map { Self.serviceTag + $0.id.uuidString } ?? model.settings.selectedModel },
            set: { tag in
                guard tag.hasPrefix(Self.serviceTag) else { return model.activateModel(tag) }
                model.chooseFileTranscriptionService(UUID(uuidString: String(tag.dropFirst(Self.serviceTag.count))))
            }
        )
    }

    private var installedGroups: [(ModelCategory, [ModelVariant])] {
        let installed = Set(model.availableModels.filter(\.isInstalled).map(\.name))
        return ModelCatalog.groupedForPicker(isInstalled: { installed.contains($0) }).compactMap { category, variants in
            let kept = variants.filter { installed.contains($0.id) }
            return kept.isEmpty ? nil : (category, kept)
        }
    }

    private var currentLabel: String {
        if let variant = ModelCatalog.variant(id: model.settings.selectedModel) {
            return variant.displayName
        }
        let installed = model.availableModels.first(where: { $0.name == model.settings.selectedModel })?.label
        return Self.capped(installed ?? model.settings.selectedModel)
    }

    static func shortLabel(for displayName: String) -> String {
        let replacements: [String: String] = [
            "Whisper Large v3 Turbo": "Whisper Turbo",
            "Whisper Large v3": "Whisper Large",
            "Whisper Tiny (English)": "Whisper Tiny EN",
            "Parakeet TDT 0.6B v2": "Parakeet v2",
            "Parakeet TDT 0.6B v3": "Parakeet v3",
            "Distil Whisper Large v3": "Distil Large",
        ]
        return capped(replacements[displayName] ?? displayName)
    }

    /// The catalog's own names all fit; an uncurated model id would push the header's other controls aside.
    static let labelCharacterCap = 24

    static func capped(_ label: String) -> String {
        label.count <= labelCharacterCap ? label : String(label.prefix(labelCharacterCap - 1)) + "…"
    }
}

/// The whole catalog, so a pick can start a download; Installed only narrows it. With `offersServices`, the online
/// services a file can be sent to follow the models.
struct ModelPickerPopover: View {
    @Environment(AppModel.self) private var model
    @Binding var searchText: String
    @Binding var installedOnly: Bool
    var offersServices = false

    private var groups: [(ModelCategory, [ModelVariant])] {
        let installed = Set(model.availableModels.filter(\.isInstalled).map(\.name))
        return ModelCatalog.groupedForPicker(isInstalled: { installed.contains($0) }, memory: model.physicalMemoryBytes)
    }

    var body: some View {
        VStack(spacing: 0) {
            searchField
                .onAppear { model.modelPickerAppeared() }
                .padding(.horizontal, DS.Spacing.small)
                .padding(.top, DS.Spacing.tight)
                .padding(.bottom, DS.Spacing.snug)

            installedOnlyToggle
                .padding(.horizontal, DS.Spacing.regular)
                .padding(.bottom, DS.Spacing.tight)

            PillPopoverList {
                let filtered = filteredGroups
                let services = filteredServices
                if filtered.isEmpty && services.isEmpty {
                    Text("No models match")
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.secondaryText)
                        .padding(.horizontal, DS.Spacing.regular)
                        .padding(.vertical, DS.Spacing.small)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    if let pinned = pinnedVariant {
                        PillPopoverSectionHeader(title: String(localized: "Pinned"))
                        row(for: pinned)
                            .contextMenu {
                                Button("Unpin") { model.settings.pinnedModel = "" }
                            }
                    }
                    ForEach(filtered, id: \.0) { category, variants in
                        PillPopoverSectionHeader(title: category.title)
                        ForEach(variants, id: \.id) { variant in
                            row(for: variant)
                                .contextMenu {
                                    if model.settings.pinnedModel == variant.id {
                                        Button("Unpin") { model.settings.pinnedModel = "" }
                                    } else {
                                        Button("Pin to Top") { model.settings.pinnedModel = variant.id }
                                    }
                                }
                        }
                    }
                    if !services.isEmpty {
                        PillPopoverSectionHeader(title: String(localized: "Online services"))
                        ForEach(services) { service in
                            serviceRow(for: service)
                        }
                    }
                }
            }

            if offersServices {
                serviceNotes
            }

            if !installedOnly, let note = model.hiddenModelsNote {
                Text(verbatim: note)
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, DS.Spacing.regular)
                    .padding(.top, DS.Spacing.tight)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .axLeaf("ModelPicker.Label.HiddenModels")
            }

            Divider().padding(.vertical, DS.Spacing.tight)
            PillPopoverRow(
                title: String(localized: "Manage models…"),
                leading: .symbol(SettingsRoute.localModels.symbol),
                action: { model.openSettings(route: .localModels) }
            )
        }
        .padding(.horizontal, DS.Spacing.snug)
    }

    private func row(for variant: ModelVariant) -> some View {
        PillPopoverRow(
            title: variant.displayName,
            subtitle: subtitle(for: variant),
            badge: Self.scopeBadge(for: variant),
            isSelected: variant.id == model.settings.selectedModel && !servicePicked,
            leading: .tile(ModelEngineIcon.symbol(for: variant.engineID), tint: ModelEngineIcon.tint(for: variant.engineID)),
            trailing: Self.trailing(
                for: variant, isInstalled: isInstalled(variant), coming: model.modelDownload.lane.download(variant.id)?.fraction
            ),
            dismissesOnSelect: isInstalled(variant),
            action: { select(variant: variant) }
        )
    }

    private var servicePicked: Bool {
        offersServices && model.fileTranscriptionService != nil
    }

    private var filteredServices: [AIServiceConfig] {
        guard offersServices else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return model.transcriptionServices.filter { query.isEmpty || $0.name.lowercased().contains(query) }
    }

    private func serviceRow(for service: AIServiceConfig) -> some View {
        PillPopoverRow(
            title: service.name,
            subtitle: service.audioRouteLabel(service.transcriptionService?.model ?? ""),
            isSelected: model.fileTranscriptionService?.id == service.id,
            leading: .tile(ModelEngineIcon.symbol(for: .cloud), tint: ModelEngineIcon.tint(for: .cloud)),
            action: { model.chooseFileTranscriptionService(service.id) }
        )
        .axLeaf("ModelPicker.Row.Service.\(service.axSlug)")
    }

    @ViewBuilder
    private var serviceNotes: some View {
        let notes = [model.cloudTranscriptionNotice, model.cloudTranscriptionScopeNote, model.cloudTranscriptionFallbackNotice]
            .compactMap { $0 }
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                ForEach(notes, id: \.self) { note in
                    Text(verbatim: note)
                }
            }
            .font(DS.Font.caption)
            .foregroundStyle(DS.Color.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, DS.Spacing.regular)
            .padding(.top, DS.Spacing.tight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .axLeaf("ModelPicker.Label.OnlineService")
        }
    }

    /// Built-in engines report no download size; "Zero kB" reads like a bug next to real sizes.
    static func sizeLabel(_ variant: ModelVariant) -> String {
        variant.sizeBytes > 0 ? AppFormat.byteSize(variant.sizeBytes) : String(localized: "Built in")
    }

    /// A restricted language scope narrows the language picker, and the badge says so before the pick.
    static func scopeBadge(for variant: ModelVariant) -> String? {
        guard case .some(.only(let codes)) = variant.languageScope else { return nil }
        if codes == ["en"] { return String(localized: "English only") }
        return String(localized: "\(codes.count) languages")
    }

    static func trailing(for variant: ModelVariant, isInstalled: Bool, coming: Double?) -> PillPopoverRow.Trailing {
        if let coming { return .progress(coming) }
        return isInstalled ? .text(sizeLabel(variant)) : .download(sizeLabel(variant))
    }

    private var searchField: some View {
        SearchPill(text: $searchText, placeholder: "Search models", leaf: "ModelPicker.TextField.Search")
    }

    private var installedOnlyToggle: some View {
        Toggle(isOn: $installedOnly) {
            Text("Installed only")
                .font(DS.Font.secondary)
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
        .frame(maxWidth: .infinity, alignment: .leading)
        .axLeaf("ModelPicker.Toggle.InstalledOnly")
    }

    private var filteredGroups: [(ModelCategory, [ModelVariant])] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return groups.compactMap { category, variants in
            let matches = variants.filter { variant in
                if installedOnly && !isInstalled(variant) { return false }
                if query.isEmpty { return true }
                return variant.displayName.lowercased().contains(query)
            }
            return matches.isEmpty ? nil : (category, matches)
        }
    }

    private var pinnedVariant: ModelVariant? {
        guard !model.settings.pinnedModel.isEmpty, let pinned = ModelCatalog.variant(id: model.settings.pinnedModel),
              ModelCatalog.isListed(pinned.id, installed: isInstalled(pinned), memory: model.physicalMemoryBytes)
        else { return nil }
        return pinned
    }

    private func isInstalled(_ variant: ModelVariant) -> Bool {
        model.availableModels.first(where: { $0.name == variant.id })?.isInstalled ?? false
    }

    private func subtitle(for variant: ModelVariant) -> String {
        let downloads = model.modelDownload
        if downloads.lane.download(variant.id) != nil, downloads.takesOver(variant.id) {
            return String(localized: "Takes over when it's here")
        }
        return downloads.failures[variant.id] ?? variant.localizedTagline
    }

    private func select(variant: ModelVariant) {
        model.pickModel(variant.id, isInstalled: isInstalled(variant)) { model.downloadModel($0, replacing: model.settings.selectedModel) }
    }
}
