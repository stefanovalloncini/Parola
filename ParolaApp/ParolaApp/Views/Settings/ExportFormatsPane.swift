import SwiftUI
import AppKit
import ParolaCore

struct ExportFormatsPane: View {
    @Environment(AppModel.self) private var model
    @State private var renaming: UUID?
    @State private var draftName: String = ""
    @State private var pendingDelete: ExportPreset?

    var body: some View {
        @Bindable var settings = model.settings
        return SettingsForm {
            SettingsSection {
                ForEach(Array(model.exportPresets.enumerated()), id: \.element.id) { index, preset in
                    ExportPresetRow(
                        preset: preset,
                        isRenaming: renaming == preset.id,
                        draftName: $draftName,
                        onStartRename: {
                            draftName = preset.name
                            renaming = preset.id
                        },
                        nameTaken: renaming == preset.id
                            && model.exportPresetNameProblem(draftName, excluding: preset.id) == .duplicate,
                        onCommitRename: {
                            if model.exportPresetNameProblem(draftName, excluding: preset.id) == .duplicate { return }
                            model.renameExportPreset(id: preset.id, to: draftName)
                            renaming = nil
                        },
                        canMoveUp: index > 0,
                        canMoveDown: index < model.exportPresets.count - 1,
                        onMoveUp: { model.moveExportPreset(id: preset.id, by: -1) },
                        onMoveDown: { model.moveExportPreset(id: preset.id, by: 1) },
                        onDelete: {
                            if model.exportPresetUse(id: preset.id).isUsed {
                                pendingDelete = preset
                            } else {
                                model.deleteExportPreset(id: preset.id)
                            }
                        }
                    )
                }
            }

            SettingHelper(text: "The Export As menu, Auto-Export and the Queue write these. To add one, choose Save as Preset in the Export sheet.")

            SettingsSection("Copying, and exporting several at once") {
                SettingRow("Subtitle line length",
                           description: "For subtitle files, and for the warning about long lines in a transcript.") {
                    Picker("", selection: $settings.subtitleCaptionLengthRaw) {
                        ForEach(CaptionLength.allCases) { preset in
                            Text(preset.displayName).tag(preset.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 200, alignment: .trailing)
                    .axLeaf("ExportFormats.Picker.SubtitleLength")
                }
                SettingRow("Markdown timestamps",
                           description: "Each paragraph starts with its time.") {
                    Toggle("", isOn: $settings.markdownTimestamps).labelsHidden()
                        .axLeaf("ExportFormats.Toggle.MarkdownTimestamps")
                }
                SettingRow("Plain text timestamps",
                           description: "Each line starts with its time.") {
                    Toggle("", isOn: $settings.txtExportTimestamps).labelsHidden()
                        .axLeaf("ExportFormats.Toggle.TxtTimestamps")
                }
                SettingRow("HTML theme",
                           description: "The colors of an exported web page.") {
                    Picker("", selection: $settings.htmlExportThemeRaw) {
                        ForEach(HtmlExportTheme.allCases) { theme in
                            Text(theme.displayName).tag(theme.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 160, alignment: .trailing)
                    .axLeaf("ExportFormats.Picker.HtmlTheme")
                }
            }

            SettingHelper(text: "A preset keeps its own settings.")

            PersonalDataSettings()

            ResetPaneButton(scope: .exportFormats)
        }
        .confirmationDialog(
            pendingDeleteTitle,
            isPresented: isConfirmingDelete,
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { preset in
            Button("Delete", role: .destructive) {
                model.deleteExportPreset(id: preset.id)
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: { preset in
            Text(verbatim: model.exportPresetUse(id: preset.id).deleteMessage)
        }
    }

    private var isConfirmingDelete: Binding<Bool> {
        Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
    }

    private var pendingDeleteTitle: String {
        String(localized: "Delete “\(pendingDelete?.name ?? "")”?")
    }

    static func blurb(for format: ExportFormat) -> LocalizedStringKey {
        switch format {
        case .txt: return "Plain text."
        case .srt: return "Subtitles that nearly every video app reads."
        case .vtt: return "Subtitles for videos on web pages."
        case .json: return "All the transcript's data in one file, for developers."
        case .jsonl: return "The same data, one line for each segment, for scripts."
        case .md: return "Text with simple formatting, for notes apps."
        case .html: return "Web page in a light, dark, or sepia theme."
        case .csv: return "Spreadsheet rows: start, end, speaker, text."
        case .tsv: return "The same rows as CSV, with tabs between the columns."
        case .docx: return "Word document with speaker names."
        case .pdf: return "Print-ready document."
        case .fcpxml: return "Final Cut Pro project with the transcript as captions."
        case .lrc: return "Timed lyric lines for music players."
        case .dote: return "Timed lines with a speaker each, in DOTE's JSON."
        case .avid: return "Captions for Avid, timed to the frame."
        }
    }
}

private struct ExportPresetRow: View {
    let preset: ExportPreset
    let isRenaming: Bool
    @Binding var draftName: String
    let onStartRename: () -> Void
    let nameTaken: Bool
    let onCommitRename: () -> Void
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.regular) {
                VStack(alignment: .leading, spacing: 2) {
                    if isRenaming {
                        TextField("", text: $draftName)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 220)
                            .onSubmit(onCommitRename)
                            .axLeaf("ExportFormats.TextField.Name.\(ExportPresetChecks.slug(preset))")
                    } else {
                        ExportPresetChecks.label(preset)
                            .font(DS.Font.body)
                            .foregroundStyle(DS.Color.primaryText)
                    }
                    Text(nameTaken ? LocalizedStringKey("A preset with this name already exists.") : ExportFormatsPane.blurb(for: preset.spec.format))
                        .font(.subheadline)
                        .foregroundStyle(nameTaken ? AnyShapeStyle(DS.Color.dangerText) : AnyShapeStyle(.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: DS.Spacing.small)
                if ExportPresetChecks.needsExtensionChip(preset) {
                    BatchFormatChip(extension: preset.spec.format.fileExtension)
                }
                controls
            }
        }
        .lightsRowActions()
    }

    private var controls: some View {
        HStack(spacing: DS.Spacing.tight) {
            Button(action: onMoveUp) { Image(systemName: "chevron.up") }
                .disabled(!canMoveUp)
                .help("Move up")
                .accessibilityLabel("Move up")
                .axLeaf("ExportFormats.Button.MoveUp.\(ExportPresetChecks.slug(preset))")
            Button(action: onMoveDown) { Image(systemName: "chevron.down") }
                .disabled(!canMoveDown)
                .help("Move down")
                .accessibilityLabel("Move down")
                .axLeaf("ExportFormats.Button.MoveDown.\(ExportPresetChecks.slug(preset))")
            Button(action: isRenaming ? onCommitRename : onStartRename) {
                Image(systemName: isRenaming ? "checkmark" : "pencil")
            }
            .help(isRenaming ? "Save the name" : "Rename")
            .accessibilityLabel(isRenaming ? "Save the name" : "Rename")
            .axLeaf("ExportFormats.Button.Rename.\(ExportPresetChecks.slug(preset))")
            Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                .disabled(preset.isBuiltIn)
                .help("Delete this preset")
                .accessibilityLabel("Delete this preset")
                .axLeaf("ExportFormats.Button.Delete.\(ExportPresetChecks.slug(preset))")
        }
        .buttonStyle(.rowAction)
    }
}

struct BatchExportSettingsPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingsForm {
            SettingsSection("Export Presets") {
                VStack(alignment: .leading, spacing: DS.Spacing.small) {
                    Text("Written beside each file when you transcribe several at once.")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                    ExportPresetChecks(
                        presets: model.exportPresets,
                        leafPrefix: "BatchExport",
                        isOn: { model.batchExportPresetIDs.contains($0) },
                        setOn: { id, isOn in model.setBatchExportPreset(id, selected: isOn) }
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            SettingsSection {
                SettingRow("Queue",
                           description: "You can pick the presets there too.") {
                    Button("Open Queue") {
                        model.openBatch()
                        model.bringMainWindowForward()
                    }
                    .axLeaf("BatchExport.Button.OpenBatch")
                }
            }
            SettingHelper(text: "To transcribe several files, open them together or drop a folder on Parola's window.")
            ResetPaneButton(scope: .batchExport)
        }
    }
}
