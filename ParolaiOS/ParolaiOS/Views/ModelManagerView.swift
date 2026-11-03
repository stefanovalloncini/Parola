import SwiftUI
import ParolaCore

struct ModelManagerView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var filter: ModelFilter = .all
    @State private var confirmingDelete: ModelInfo?

    private var showsControls: Bool { model.availableModels.count >= 8 }

    var body: some View {
        let matches = filtered
        let onDevice = matches.filter(\.isInstalled)
        let available = matches.filter { !$0.isInstalled }

        List {
            if matches.isEmpty {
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
            if !available.isEmpty {
                Section("Available to Download") {
                    ForEach(available) { entry in row(entry) }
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
            titleVisibility: .visible
        ) {
            Button("Delete Model", role: .destructive) {
                if let confirmingDelete { model.deleteModel(confirmingDelete.name) }
                confirmingDelete = nil
            }
            Button("Cancel", role: .cancel) { confirmingDelete = nil }
        } message: {
            Text("You can download it again later.")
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

    private func row(_ entry: ModelInfo) -> some View {
        HStack(spacing: DS.Spacing.regular) {
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                Text(entry.label).font(.body)
                Text(meta(entry))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            trailing(entry)
        }
        .accessibilityElement(children: .combine)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if entry.isInstalled, entry.name != model.settings.modelName {
                Button(role: .destructive) { confirmingDelete = entry } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(model.modelsBeingDeleted.contains(entry.name))
            }
        }
    }

    @ViewBuilder
    private func trailing(_ entry: ModelInfo) -> some View {
        if entry.name == model.settings.modelName, entry.isInstalled {
            Text("In Use")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(DS.Color.accentInk)
                .padding(.horizontal, DS.Spacing.regular)
                .padding(.vertical, DS.Spacing.snug)
                .background(Capsule(style: .continuous).fill(DS.Color.selectionWash))
        } else if let progress = model.modelDownloads[entry.name] {
            Button { model.cancelModelDownload(entry.name) } label: {
                ZStack {
                    Circle().stroke(Color(.tertiarySystemFill), lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(DS.Color.accentFill, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    RoundedRectangle(cornerRadius: 1.5).fill(DS.Color.accentFill).frame(width: 7, height: 7)
                }
                .frame(width: 24, height: 24)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Cancel download"))
            .accessibilityValue(Text(progress.formatted(.percent.precision(.fractionLength(0)))))
        } else if !entry.isInstalled {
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
        return "\(size) · \(language)"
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
