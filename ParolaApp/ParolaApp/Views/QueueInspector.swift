import SwiftUI
import ParolaCore

/// The Queue's inspector: which presets Parola writes beside each file as it finishes.
struct QueueInspector: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.small) {
                SectionCaption("Export Presets")
                Text("Written next to each file as it finishes.")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                if QueueOutcome.QueuedLinks(model.batchBuckets.allRows) != .none {
                    Text("Links have no file to write next to. Their exports follow the Auto-Export rules.")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                }
                if model.batchExportPresetIDs.isEmpty {
                    Text("No presets selected")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .padding(.top, DS.Spacing.tight)
                }
                ExportPresetChecks(
                    presets: model.exportPresets,
                    leafPrefix: "Export",
                    isOn: { model.batchExportPresetIDs.contains($0) },
                    setOn: { id, isOn in model.setBatchExportPreset(id, selected: isOn) }
                )
                .padding(.top, DS.Spacing.tight)
                Button {
                    model.openSettings(route: .exportFormats)
                } label: {
                    Text("Edit Presets…")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.accentInk)
                }
                .buttonStyle(.quiet)
                .padding(.top, DS.Spacing.small)
                .axLeaf("Button.EditPresets")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.Layout.inspectorPadding)
        }
        .headerBandSource()
        .chromeSurface()
        .axBranch("Inspector")
    }
}

struct BatchFormatChip: View {
    let `extension`: String

    var body: some View {
        Text(".\(`extension`)")
            .font(DS.Font.mono)
            .foregroundStyle(DS.Color.secondaryText)
            .padding(.horizontal, DS.Spacing.snug)
            .padding(.vertical, DS.Spacing.hair)
            .background(
                Capsule().fill(DS.Color.separator.opacity(0.4))
            )
    }
}
