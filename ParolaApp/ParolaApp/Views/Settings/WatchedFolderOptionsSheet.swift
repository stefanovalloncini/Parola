import SwiftUI
import ParolaCore

struct WatchedFolderOptionsSheet: View {
    @Environment(AppModel.self) private var model
    let store: WatchedFoldersStore
    let folder: WatchedFolder
    let onClose: () -> Void

    private var options: WatchedFolderOptions { store.options(for: folder.id) }

    var body: some View {
        SheetFrame(titleVerbatim: String(localized: "Options for \(folder.displayName)"), onClose: onClose) {
            Form {
                transcriptionSection
                translationSection
                exportSection
                if model.delivery.destinationsEnabled {
                    sendSection
                }
            }
            .formStyle(.grouped)
        } footer: {
            HStack {
                Spacer()
                Button("Done", action: onClose)
                    .sheetPrimaryAction()
                    .keyboardShortcut(.defaultAction)
                    .axLeaf("WatchedFolders.Options.Button.Done")
            }
        }
        .sheetDescription(Text(verbatim: (folder.displayPath as NSString).abbreviatingWithTildeInPath))
        .sheetSize(width: 560, minHeight: 440, maxHeight: 720)
    }

    private var transcriptionSection: some View {
        SettingsSection("New Files") {
            if model.features.isEnabled(.batch) {
                SettingRow("Auto-Transcribe", description: "Off: new files wait in the Queue until you start them.") {
                    Toggle("", isOn: binding(\.autoTranscribes)).labelsHidden()
                        .axLeaf("WatchedFolders.Options.Toggle.AutoTranscribe")
                }
            }
            if !model.transcriptionServices.isEmpty || options.transcriptionServiceID != nil {
                SettingRow("Transcribe With", descriptionVerbatim: serviceDescription) {
                    servicePicker
                }
            }
            SettingRow("Folder Depth") {
                Picker("", selection: binding(\.includesSubfolders)) {
                    Text("This Folder Only").tag(false)
                    Text("Include Subfolders").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 200, alignment: .trailing)
                .axLeaf("WatchedFolders.Options.Picker.Depth")
            }
            SettingRow(
                "Save to Library",
                description: options.libraryToggleIsEnabled
                    ? "Off: the transcript is only exported."
                    : "Choose an export format first."
            ) {
                libraryToggle
            }
            if !model.libraryFolders.isEmpty || options.libraryFolderID != nil {
                SettingRow("Library Folder", description: "New transcripts are filed in this folder.") {
                    folderPicker
                }
            }
        }
    }

    /// A service that can't be used shows as this Mac, which is where the files go, and the line under it says why.
    private var servicePicker: some View {
        Picker("", selection: Binding(
            get: { model.transcriptionService(id: store.options(for: folder.id).transcriptionServiceID)?.id },
            set: { value in
                var changed = store.options(for: folder.id)
                changed.transcriptionServiceID = value
                store.setOptions(changed, for: folder.id)
            }
        )) {
            Text("On This Mac").tag(UUID?.none)
            ForEach(model.transcriptionServices) { service in
                Text(verbatim: service.name).tag(Optional(service.id))
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(width: 200, alignment: .trailing)
        .axLeaf("WatchedFolders.Options.Picker.TranscribeWith")
    }

    private var serviceDescription: String? {
        let chosen = options.transcriptionServiceID
        if let service = model.transcriptionService(id: chosen) {
            return String(localized: "Every file that arrives in this folder is sent to \(service.name).")
        }
        return model.cloudFallbackNotice(forService: chosen)
    }

    private var folderPicker: some View {
        let tree = model.libraryFolders
        return Picker("", selection: Binding(
            get: { tree.resolved(store.options(for: folder.id).libraryFolderID) },
            set: { value in
                var changed = store.options(for: folder.id)
                changed.libraryFolderID = value
                store.setOptions(changed, for: folder.id)
            }
        )) {
            Text("None").tag(UUID?.none)
            ForEach(tree.paths(), id: \.folder.id) { item in
                Text(verbatim: item.path.replacingOccurrences(of: "/", with: " › ")).tag(Optional(item.folder.id))
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(width: 200, alignment: .trailing)
        .disabled(!options.keepsTranscriptInLibrary)
        .axLeaf("WatchedFolders.Options.Picker.LibraryFolder")
    }

    @ViewBuilder private var libraryToggle: some View {
        let toggle = Toggle("", isOn: binding(\.savesToLibrary)).labelsHidden()
        if options.libraryToggleIsEnabled {
            toggle.axLeaf("WatchedFolders.Options.Toggle.SaveToLibrary")
        } else {
            toggle.disabled(true).help("Choose an export format first.")
                .axLeaf("WatchedFolders.Options.Toggle.SaveToLibrary")
        }
    }

    private var translationSection: some View {
        SettingsSection("Translation") {
            SettingRow(
                "Translate",
                description: options.keepsTranscriptInLibrary
                    ? "Translates each new transcript once it is in the library."
                    : "Only transcripts saved to the library are translated."
            ) {
                Picker("", selection: binding(\.translates)) {
                    Text("As in Settings").tag(Bool?.none)
                    Text("Translate").tag(Bool?.some(true))
                    Text("Don't Translate").tag(Bool?.some(false))
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 200, alignment: .trailing)
                .disabled(!options.keepsTranscriptInLibrary)
                .axLeaf("WatchedFolders.Options.Picker.Translate")
            }
            if options.translates == true {
                SettingRow("Translate Into") {
                    Picker("", selection: binding(\.translationTarget)) {
                        Text("As in Settings").tag(String?.none)
                        ForEach(TranslationTargets.named(from: model.translationCoordinator.knownTargets ?? SupportedLanguages.codes, excluding: nil), id: \.code) { target in
                            Text(verbatim: target.name).tag(Optional(target.code))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 200, alignment: .trailing)
                    .axLeaf("WatchedFolders.Options.Picker.TranslationTarget")
                }
            }
        }
    }

    private var exportSection: some View {
        SettingsSection("Export") {
            VStack(alignment: .leading, spacing: DS.Spacing.small) {
                Text("Export Formats").font(DS.Font.bodyStrong)
                ExportPresetChecks(
                    presets: model.exportPresets,
                    leafPrefix: "WatchedFolders.Options",
                    isOn: { options.exportPresetIDs.contains($0) },
                    setOn: { id, isOn in
                        var changed = options
                        if isOn {
                            guard !changed.exportPresetIDs.contains(id) else { return }
                            changed.exportPresetIDs.append(id)
                        } else {
                            changed.exportPresetIDs.removeAll { $0 == id }
                        }
                        store.setOptions(changed, for: folder.id)
                    }
                )
            }
            SettingRow(
                "Export To",
                description: model.settings.autoExportFolder == nil ? "Choose an Auto-Export folder in Auto-Export settings." : nil
            ) {
                Picker("", selection: binding(\.exportsToAutoExportFolder)) {
                    Text("Next to the File").tag(false)
                    Text("Auto-Export Folder").tag(true)
                        .disabled(!options.offersAutoExportFolder(chosen: model.settings.autoExportFolder != nil))
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 200, alignment: .trailing)
                .disabled(!options.exportsFiles)
                .axLeaf("WatchedFolders.Options.Picker.ExportTo")
            }
            SettingRow("Also Export the Recording", description: extraDescription(
                ready: "Copies each new file to the Auto-Export folder.",
                notKept: "Only files saved to the library are copied."
            )) {
                Toggle("", isOn: binding(\.exportsRecording)).labelsHidden()
                    .disabled(!extrasAreAvailable)
                    .axLeaf("WatchedFolders.Options.Toggle.ExportRecording")
            }
            if model.features.isEnabled(.ai) {
                SettingRow("Also Export the AI Summary", description: extraDescription(
                    ready: "Writes each summary to the Auto-Export folder as a Markdown file, when it is ready.",
                    notKept: "Only transcripts saved to the library get a summary."
                )) {
                    Picker("", selection: binding(\.exportsSummary)) {
                        Text("As in Settings").tag(Bool?.none)
                        Text("Export").tag(Bool?.some(true))
                        Text("Don't Export").tag(Bool?.some(false))
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 200, alignment: .trailing)
                    .disabled(!extrasAreAvailable)
                    .axLeaf("WatchedFolders.Options.Picker.ExportSummary")
                }
            }
        }
    }

    private var extrasAreAvailable: Bool {
        model.settings.autoExportFolder != nil && options.keepsTranscriptInLibrary
    }

    private func extraDescription(ready: LocalizedStringKey, notKept: LocalizedStringKey) -> LocalizedStringKey {
        if model.settings.autoExportFolder == nil { return "Choose an Auto-Export folder in Auto-Export settings." }
        return options.keepsTranscriptInLibrary ? ready : notKept
    }

    private var sendSection: some View {
        let destinations = model.delivery.sendableDestinations
        return SettingsSection("Send To") {
            SettingRow("Send", descriptionVerbatim: sendDescription(hasDestinations: !destinations.isEmpty)) {
                Picker("", selection: Binding(
                    get: { store.options(for: folder.id).sends },
                    set: { value in
                        var changed = store.options(for: folder.id)
                        changed.sends = value
                        // A folder that starts sending on its own starts from the destinations that already send.
                        if value == true, changed.destinationIDs.isEmpty {
                            changed.destinationIDs = destinations.filter(\.autoSend).map(\.id)
                        }
                        store.setOptions(changed, for: folder.id)
                    }
                )) {
                    Text("As in Settings").tag(Bool?.none)
                    Text("Send").tag(Bool?.some(true))
                    Text("Don't Send").tag(Bool?.some(false))
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 200, alignment: .trailing)
                .disabled(!options.keepsTranscriptInLibrary || (destinations.isEmpty && options.sends == nil))
                .axLeaf("WatchedFolders.Options.Picker.Send")
            }
            if options.sends == true {
                ForEach(destinations, id: \.id) { destination in
                    SettingRow(titleVerbatim: destination.name) {
                        Toggle("", isOn: destinationBinding(destination.id))
                            .labelsHidden()
                            .accessibilityLabel(Text(verbatim: destination.name))
                            .axLeaf("WatchedFolders.Options.Toggle.Destination.\(destination.id.uuidString)")
                    }
                }
            }
        }
    }

    private func sendDescription(hasDestinations: Bool) -> String {
        if !options.keepsTranscriptInLibrary { return String(localized: "Only transcripts saved to the library are sent.") }
        if !hasDestinations { return String(localized: "Add a destination in Send To settings first.") }
        switch options.sends {
        case true?: return String(localized: "Sends each new transcript to the destinations switched on below.")
        case false?: return String(localized: "New transcripts from this folder are not sent.")
        case nil: return String(localized: "Sends each new transcript to the destinations with Send automatically on.")
        }
    }

    private func destinationBinding(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { store.options(for: folder.id).destinationIDs.contains(id) },
            set: { isOn in
                var changed = store.options(for: folder.id)
                changed.destinationIDs.removeAll { $0 == id }
                if isOn { changed.destinationIDs.append(id) }
                store.setOptions(changed, for: folder.id)
            }
        )
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<WatchedFolderOptions, Value>) -> Binding<Value> {
        Binding(
            get: { store.options(for: folder.id)[keyPath: keyPath] },
            set: { value in
                var changed = store.options(for: folder.id)
                changed[keyPath: keyPath] = value
                store.setOptions(changed, for: folder.id)
            }
        )
    }
}
