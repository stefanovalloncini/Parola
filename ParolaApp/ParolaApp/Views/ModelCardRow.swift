import SwiftUI
import ParolaCore

struct ModelCardRow: View {
    @Environment(AppModel.self) private var model

    enum Kind {
        case active
        case installed
        case available
        case downloading(progress: Double)
    }

    let variant: ModelVariant
    let kind: Kind
    var actualSizeBytes: Int64? = nil
    var isDeleting: Bool = false
    var downloadDisabled: Bool = false
    let primaryAction: () -> Void
    var deleteAction: (() -> Void)? = nil
    var cancelAction: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            iconTile
            VStack(alignment: .leading, spacing: 3) {
                Text(variant.displayName)
                    .font(DS.Font.bodyStrong)
                Text(meta)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                if let memoryNote {
                    Label(memoryNote, systemImage: "exclamationmark.triangle.fill")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.warningText)
                        .axLeaf("Card.Text.MemoryNote")
                }
                if !chips.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(chips) { chip in
                            ModelTagChip(label: chip.label, fill: chip.fill, text: chip.text)
                        }
                    }
                    .padding(.top, DS.Spacing.hair)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.vertical, DS.Spacing.hair)
        .contextMenu {
            if canDelete, let deleteAction {
                Button(role: .destructive, action: deleteAction) {
                    if isAdded {
                        Label("Remove", systemImage: "trash")
                    } else {
                        Label("Delete from Disk", systemImage: "trash")
                    }
                }
                .menuIcons()
                .axLeaf("Card.ContextMenuItem.Delete")
            }
        }
    }

    /// An added model's folder may be the person's only copy, so it goes to the Trash rather than off the disk.
    private var isAdded: Bool { variant.category == .added }

    private var canDelete: Bool {
        switch kind {
        case .installed: return !isDeleting
        case .active, .available, .downloading: return false
        }
    }

    private var iconTile: some View {
        ModelEngineIcon(engineID: variant.engineID)
    }

    @ViewBuilder
    private var trailing: some View {
        if isDeleting {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Deleting…")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
            }
        } else {
            switch kind {
            case .active:
                Label("Default", systemImage: "checkmark.circle.fill")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.accent)
                    .labelStyle(.titleAndIcon)
                    .axLeaf("Card.Label.Default")
            case .installed:
                HStack(spacing: 6) {
                    if let deleteAction {
                        Button(action: deleteAction) {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(DS.Color.secondaryText)
                        .help(isAdded ? String(localized: "Move this model's folder to the Trash") : String(localized: "Delete this model from disk"))
                        .accessibilityLabel(isAdded ? String(localized: "Remove \(variant.displayName)") : String(localized: "Delete \(variant.displayName)"))
                        .accessibilityIdentifier("model.\(variant.id).delete")
                        .axLeaf("Card.Button.Delete")
                    }
                    Button(action: primaryAction) {
                        Text("Use as Default")
                    }
                    .accessibilityIdentifier("model.\(variant.id).activate")
                    .axLeaf("Card.Button.Activate")
                }
            case .available:
                Button(action: primaryAction) {
                    Label("Download", systemImage: "arrow.down")
                }
                .disabled(downloadDisabled)
                .help(downloadDisabled ? "Another model is downloading. Wait or cancel it first." : "")
                .accessibilityIdentifier("model.\(variant.id).download")
                .axLeaf("Card.Button.Download")
            case .downloading(let progress):
                HStack(spacing: 8) {
                    DSProgressBar(value: progress)
                        .frame(width: 80)
                    Text(progressPercent(progress))
                        .font(DS.Font.secondaryDigits)
                        .foregroundStyle(DS.Color.secondaryText)
                    if let cancelAction {
                        Button(action: cancelAction) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(DS.Color.secondaryText)
                        }
                        .buttonStyle(.borderless)
                        .help("Cancel this download")
                        .accessibilityLabel("Cancel download of \(variant.displayName)")
                        .axLeaf("Card.Button.CancelDownload")
                    }
                }
            }
        }
    }

    private var meta: String {
        let sizeBytes = actualSizeBytes.map { Int($0) } ?? Int(variant.sizeBytes)
        guard sizeBytes > 0 else { return engineLabel }
        return "\(engineLabel) · \(AppFormat.byteSize(sizeBytes))"
    }

    private var engineLabel: String {
        variant.engineID.displayName
    }

    private var memoryNote: String? {
        guard let floor = variant.minimumMemoryBytes, model.physicalMemoryBytes < UInt64(floor) else { return nil }
        let has = AppFormat.memorySize(Int64(model.physicalMemoryBytes))
        return String(localized: "Needs \(AppFormat.memorySize(floor)) of memory. This Mac has \(has), so it may run slowly.")
    }

    private var chips: [ModelTagChip.Chip] {
        var result: [ModelTagChip.Chip] = []
        if variant.qualityTier == .best {
            result.append(.init(label: String(localized: "High accuracy"), tokens: DS.Color.warningChip))
        }
        if variant.speedTier == .fastest {
            result.append(.init(label: String(localized: "Fast"), tokens: DS.Color.successChip))
        }
        if case .some(.only(let codes)) = variant.languageScope, codes == ["en"] {
            result.append(.init(label: String(localized: "English-only"), tokens: DS.Color.neutralChip))
        }
        if isAdded {
            result.append(.init(label: String(localized: "Added"), tokens: DS.Color.neutralChip))
        }
        return result
    }

    private func progressPercent(_ value: Double) -> String {
        let clamped = max(0, min(1, value))
        return AppFormat.percent(clamped)
    }
}

/// The tile a model wears wherever it is shown: one glyph and one tint per engine.
struct ModelEngineIcon: View {
    let engineID: EngineID

    var body: some View {
        TintedIconChip(symbol: Self.symbol(for: engineID), tint: Self.tint(for: engineID), side: 34)
    }

    static func symbol(for engineID: EngineID) -> String {
        switch engineID {
        case .parakeet: return "bird"
        case .cohere: return "ear"
        case .whisperKit: return "waveform"
        case .cloud: return "cloud"
        default: return "cpu"
        }
    }

    static func tint(for engineID: EngineID) -> Color {
        switch engineID {
        case .parakeet: return .green
        case .cohere: return .orange
        case .whisperKit: return DS.Color.accent
        case .cloud: return .blue
        default: return .secondary
        }
    }
}

struct ModelTagChip: View {
    struct Chip: Identifiable {
        let label: String
        let fill: Color
        let text: Color
        var id: String { label }

        init(label: String, tokens: (fill: Color, text: Color)) {
            self.label = label
            self.fill = tokens.fill
            self.text = tokens.text
        }
    }

    let label: String
    let fill: Color
    let text: Color

    var body: some View {
        Text(label)
            .font(DS.Font.caption)
            .foregroundStyle(text)
            .padding(.horizontal, DS.Spacing.small)
            .padding(.vertical, DS.Spacing.hair)
            .background(fill, in: Capsule())
    }
}

