import SwiftUI
import ParolaCore

struct ModelManagerView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var filter: ModelFilter = .all
    @State private var confirmingDelete: ModelInfo?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var showsControls: Bool { model.availableModels.count >= 8 }

    var body: some View {
        let stopped = model.stoppedModels
        let coming = Set(model.downloadLane.downloads.map(\.id)).union(stopped.map(\.name))
        let matches = filtered.filter { !coming.contains($0.name) }
        let onDevice = matches.filter { $0.isInstalled || repairReason($0) != nil }
        let available = matches.filter { !$0.isInstalled && repairReason($0) == nil }
        let suggested = suggestion(among: available)

        List {
            let speakers = model.speakerModels.stopped
            if !model.downloadLane.downloads.isEmpty || !stopped.isEmpty || !speakers.isEmpty {
                Section("Downloads") {
                    ForEach(model.downloadLane.downloads) { ComingModelRow(download: $0, lane: model.downloadLane) }
                    ForEach(stopped) { entry in
                        StoppedModelRow(
                            title: entry.label, bytes: Int64(entry.approximateSizeBytes ?? 0), failure: model.modelFailures[entry.name],
                            incomplete: model.incompleteModels[entry.name],
                            resume: { model.downloadModel(entry.name) }, delete: { model.giveUpModelDownload(entry.name) }
                        )
                    }
                    ForEach(speakers, id: \.self) { speaker in
                        StoppedModelRow(
                            title: SpeakerModelDownloads.title(of: speaker), bytes: speaker.sizeBytes,
                            failure: model.speakerModels.failures[speaker], incomplete: model.speakerModels.incomplete[speaker],
                            resume: { model.speakerModels.start(speaker) }, delete: { model.speakerModels.delete(speaker) }
                        )
                    }
                }
            }
            if matches.isEmpty, coming.isEmpty || !query.isEmpty {
                ContentUnavailableView.search(text: query)
                    .listRowBackground(Color.clear)
            }
            if !onDevice.isEmpty {
                Section {
                    ForEach(onDevice) { entry in row(entry) }
                } header: {
                    Text("On This Device")
                } footer: {
                    storageFooter(onDevice)
                }
            }
            if let suggested {
                Section("Recommended") { row(suggested) }
            }
            if available.count > (suggested == nil ? 0 : 1) {
                Section("Available to Download") {
                    ForEach(available.filter { $0.name != suggested?.name }) { entry in row(entry) }
                }
            }
        }
        .cellularDownloadPrompt(model.downloadGate)
        .searchable(when: showsControls, text: $query, prompt: "Search models")
        .navigationTitle(Text("settings.modelsOnDevice"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsControls {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Show", selection: $filter) {
                            ForEach(ModelFilter.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Image(systemName: filter == .all
                              ? "line.3.horizontal.decrease.circle"
                              : "line.3.horizontal.decrease.circle.fill")
                    }
                    .accessibilityLabel(Text("Filter"))
                }
            }
        }
        .confirmationDialog(
            Text("Delete \(confirmingDelete?.label ?? "")?"),
            isPresented: Binding(get: { confirmingDelete != nil }, set: { if !$0 { confirmingDelete = nil } }),
            titleVisibility: .visible,
            presenting: confirmingDelete
        ) { entry in
            Button("Delete Model", role: .destructive) { model.deleteModel(entry.name) }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            if let bytes = model.modelDiskBytes[entry.name] {
                Text("Frees \(AppFormat.byteSize(bytes)). You can download it again later.")
            } else {
                Text("You can download it again later.")
            }
        }
    }

    private var filtered: [ModelInfo] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.availableModels.filter { entry in
            guard filter.matches(entry) else { return false }
            guard !trimmed.isEmpty else { return true }
            let needle = trimmed.lowercased()
            return entry.label.lowercased().contains(needle)
                || entry.name.lowercased().contains(needle)
        }
    }

    /// The model the introduction recommends, on its own above the others until it is here; a search or a filter asks for the plain list.
    private func suggestion(among available: [ModelInfo]) -> ModelInfo? {
        guard filter == .all, query.isEmpty,
              let id = OnboardingModelChoices.recommended(in: ManagedConfiguration.shared.filterAllowed(ModelCatalog.all))?.id else { return nil }
        return available.first { $0.name == id }
    }

    /// Why a model whose files are here can't run; nil for one that can, or that never finished coming.
    private func repairReason(_ entry: ModelInfo) -> IncompleteModel.Reason? {
        guard !entry.isInstalled, let reason = model.incompleteModels[entry.name]?.reason, reason != .interrupted else { return nil }
        return reason
    }

    private func row(_ entry: ModelInfo) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.small))
            : AnyLayout(HStackLayout(spacing: DS.Spacing.regular))
        return layout {
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                Text(entry.label).font(.body)
                Text(meta(entry))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let note = note(on: entry) {
                    ModelNote(text: note)
                }
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            trailing(entry)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if canDelete(entry) { deleteButton(entry) }
        }
        .contextMenu {
            if canDelete(entry) { deleteButton(entry) }
        }
    }

    private func canDelete(_ entry: ModelInfo) -> Bool {
        (entry.isInstalled || repairReason(entry) != nil) && entry.name != model.settings.modelName
            && ModelCatalog.variant(id: entry.name)?.engineID != .appleSpeech
    }

    private func deleteButton(_ entry: ModelInfo) -> some View {
        Button(role: .destructive) { confirmingDelete = entry } label: {
            Label("Delete", systemImage: "trash")
        }
        .disabled(model.modelsBeingDeleted.contains(entry.name))
    }

    private func note(on entry: ModelInfo) -> String? {
        if let reason = repairReason(entry) { return DownloadText.repairNote(reason) }
        guard !entry.isInstalled else { return nil }
        return DownloadText.roomNote(bytes: Int64(entry.approximateSizeBytes ?? 0), free: model.freeDiskBytes)
    }

    @ViewBuilder
    private func trailing(_ entry: ModelInfo) -> some View {
        if let reason = repairReason(entry) {
            Button(reason == .outdated ? "Update" : "Repair") { model.downloadModel(entry.name) }
                .buttonStyle(.bordered)
                .controlSize(.small)
        } else if entry.name == model.settings.modelName, entry.isInstalled {
            Text("In Use")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(DS.Color.accentInk)
                .padding(.horizontal, DS.Spacing.regular)
                .padding(.vertical, DS.Spacing.snug)
                .background(Capsule(style: .continuous).fill(DS.Color.selectionWash))
        } else if model.modelsBeingDeleted.contains(entry.name) {
            ProgressView()
        } else if entry.isInstalled {
            Button("Use") { model.settings.modelName = entry.name }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel(Text("Use \(entry.label)"))
        } else {
            Button { model.downloadModel(entry.name) } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.title2)
                    .foregroundStyle(DS.Color.accentInk)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Download \(entry.label)"))
        }
    }

    @ViewBuilder
    private func storageFooter(_ installed: [ModelInfo]) -> some View {
        let used = installed.reduce(0) { $0 + (model.modelDiskBytes[$1.name] ?? 0) }
        if used > 0 {
            if let free = model.freeDiskBytes {
                Text("\(AppFormat.byteSize(Int64(used))) used by models · \(AppFormat.byteSize(free)) free on this device")
            } else {
                Text("\(AppFormat.byteSize(Int64(used))) used by models")
            }
        }
    }

    private func meta(_ entry: ModelInfo) -> String {
        let size: String
        if let onDisk = model.modelDiskBytes[entry.name], entry.isInstalled {
            size = AppFormat.byteSize(Int64(onDisk))
        } else if let bytes = entry.approximateSizeBytes, bytes > 0 {
            size = AppFormat.byteSize(Int64(bytes))
        } else {
            size = String(localized: "Built in")
        }
        let language = entry.isMultilingual ? String(localized: "Multilingual") : String(localized: "English-only")
        guard !entry.isInstalled, repairReason(entry) == nil, let tagline = ModelCatalog.variant(id: entry.name)?.localizedTagline else { return "\(size) · \(language)" }
        return "\(tagline)\n\(size) · \(language)"
    }
}

/// A sign and a sentence, drawn by hand because a list row would indent a `Label` as if it were the row's own.
private struct ModelNote: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.tight) {
            Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
            Text(verbatim: text)
        }
        .font(.footnote)
        .foregroundStyle(.orange)
    }
}

private struct ComingModelRow: View {
    @Environment(AppModel.self) private var model
    let download: Download
    let lane: DownloadLane

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(verbatim: download.title).font(.body)
                Spacer(minLength: DS.Spacing.small)
                if download.state == .paused || download.state == .offline || download.state == .retrying {
                    button("play.circle", label: Text("Resume download of \(download.title)")) { lane.resume(download.id) }
                } else {
                    button("pause.circle", label: Text("Pause download of \(download.title)")) { lane.pause(download.id) }
                }
                button("xmark.circle", label: Text("Cancel download of \(download.title)")) { lane.cancel(download.id) }
            }
            VStack(alignment: .leading, spacing: DS.Spacing.snug) {
                ProgressView(value: download.fraction)
                    .tint(download.state == .running ? DS.Color.accentFill : Color(.systemGray))
                Text(verbatim: DownloadText.line(for: download))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, DS.Spacing.tight)
            .accessibilityElement(children: .combine)
            if download.state == .metered {
                Button("Download Anyway") { model.downloadAnyway(download.id) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.bottom, DS.Spacing.tight)
            }
        }
    }

    private func button(_ symbol: String, label: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(DS.Color.accentInk)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// A download that ended without its model, or that an earlier launch left unfinished: why, how much is here, and the way on.
private struct StoppedModelRow: View {
    let title: String
    let bytes: Int64
    let failure: String?
    let incomplete: IncompleteModel?
    let resume: () -> Void
    let delete: () -> Void

    var body: some View {
        HStack(spacing: DS.Spacing.regular) {
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                Text(verbatim: title).font(.body)
                if let failure {
                    ModelNote(text: failure)
                }
                if let state {
                    Text(verbatim: state)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button(action, action: resume)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .swipeActions(edge: .trailing) { deleteButton }
        .contextMenu { deleteButton }
    }

    private var action: LocalizedStringKey {
        if failure != nil { return "Try Again" }
        return incomplete.map { $0.reason != .interrupted } == true ? "Repair" : "Resume"
    }

    private var state: String? {
        guard let incomplete else { return nil }
        guard incomplete.reason == .interrupted else { return failure == nil ? DownloadText.repairNote(incomplete.reason) : nil }
        return incomplete.heldBytes > 0 ? DownloadText.stopped(at: incomplete.heldBytes, of: bytes) : nil
    }

    private var deleteButton: some View {
        Button(role: .destructive, action: delete) {
            Label("Delete", systemImage: "trash")
        }
        .accessibilityLabel(Text("Delete the unfinished download of \(title)"))
    }
}

enum ModelFilter: String, CaseIterable, Identifiable, Hashable {
    case all
    case englishOnly
    case multilingual

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .all: "All"
        case .englishOnly: "English-only"
        case .multilingual: "Multilingual"
        }
    }

    func matches(_ info: ModelInfo) -> Bool {
        switch self {
        case .all: true
        case .englishOnly: !info.isMultilingual
        case .multilingual: info.isMultilingual
        }
    }
}
