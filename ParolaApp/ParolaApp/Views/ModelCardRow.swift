import SwiftUI
import ParolaCore

struct ModelCardRow: View {
    @Environment(AppModel.self) private var model

    enum Kind {
        case active
        case installed
        case available
        /// The one Parola suggests, with why.
        case suggested(String)
        /// Its files are here but it can't run until a few come down again.
        case needsRepair(IncompleteModel.Reason)
    }

    let variant: ModelVariant
    let kind: Kind
    var actualSizeBytes: Int64? = nil
    /// What an installed model is used for, how fast it was here, and when it last wrote.
    var facts: [String] = []
    var isDeleting: Bool = false
    let primaryAction: () -> Void
    var deleteAction: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ModelEngineIcon(engineID: variant.engineID)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: DS.Spacing.snug) {
                    Text(variant.displayName)
                        .font(DS.Font.bodyStrong)
                    ForEach(chips) { chip in
                        ModelTagChip(label: chip.label, fill: chip.fill, text: chip.text)
                    }
                }
                Text(verbatim: meta)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if !facts.isEmpty {
                    Text(verbatim: facts.joined(separator: " · "))
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .axLeaf("Card.Text.Facts")
                }
                ForEach([repairNote, memoryNote, roomNote].compactMap { $0 }, id: \.self) { note in
                    Label(note, systemImage: "exclamationmark.triangle.fill")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.warningText)
                        .fixedSize(horizontal: false, vertical: true)
                        .axLeaf("Card.Text.Note")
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
        case .installed, .needsRepair: return !isDeleting
        case .active, .available, .suggested: return false
        }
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
                    deleteButton
                    Button(action: primaryAction) {
                        Text("Use as Default")
                    }
                    .accessibilityIdentifier("model.\(variant.id).activate")
                    .axLeaf("Card.Button.Activate")
                }
            case .needsRepair(let reason):
                HStack(spacing: 6) {
                    deleteButton
                    Button(action: primaryAction) {
                        reason == .outdated ? Text("Update") : Text("Repair")
                    }
                    .help("Downloads only the files that are missing or have changed")
                    .axLeaf("Card.Button.Repair")
                }
            case .available:
                downloadButton
            case .suggested:
                downloadButton.buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder
    private var deleteButton: some View {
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
    }

    private var downloadButton: some View {
        Button(action: primaryAction) {
            Label("Download", systemImage: "arrow.down")
        }
        .help("Downloads \(variant.displayName) and keeps it on this Mac")
        .accessibilityLabel("Download \(variant.displayName)")
        .accessibilityIdentifier("model.\(variant.id).download")
        .axLeaf("Card.Button.Download")
    }

    private var meta: String {
        let sizeBytes = actualSizeBytes ?? variant.sizeBytes
        let size = sizeBytes > 0 ? AppFormat.byteSize(sizeBytes) : nil
        switch kind {
        case .suggested(let why): return [why, size].compactMap { $0 }.joined(separator: "\n")
        case .available: return [variant.localizedTagline, size].compactMap { $0 }.joined(separator: " · ")
        case .active, .installed, .needsRepair:
            guard let size else { return variant.localizedTagline }
            return "\(variant.engineID.displayName) · \(size)"
        }
    }

    private var repairNote: String? {
        guard case .needsRepair(let reason) = kind else { return nil }
        return DownloadText.repairNote(reason)
    }

    private var memoryNote: String? {
        guard let floor = variant.minimumMemoryBytes, model.physicalMemoryBytes < UInt64(floor) else { return nil }
        let has = AppFormat.memorySize(Int64(model.physicalMemoryBytes))
        return String(localized: "Needs \(AppFormat.memorySize(floor)) of memory. This Mac has \(has), so it may run slowly.")
    }

    private var roomNote: String? {
        switch kind {
        case .available, .suggested: DownloadText.roomNote(bytes: variant.sizeBytes, free: model.modelsDiskSpace?.freeBytes)
        case .active, .installed, .needsRepair: nil
        }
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

