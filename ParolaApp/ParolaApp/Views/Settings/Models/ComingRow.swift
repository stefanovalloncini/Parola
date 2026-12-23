import SwiftUI
import ParolaCore
import ParolaSpeech

/// Something on its way to this Mac: a speech model, a language model or a voice, whichever page asked for it.
struct ComingRow: View {
    let download: Download
    let lane: DownloadLane

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            DownloadIcon(id: download.id)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: download.title)
                    .font(DS.Font.bodyStrong)
                DownloadProgress(download: download, lane: lane, leaf: "Coming")
            }
        }
        .padding(.vertical, DS.Spacing.hair)
    }
}

/// A download that ended without its model, or that an earlier launch left unfinished: why, how much is here, and the way on.
struct StoppedRow: View {
    @Environment(AppModel.self) private var model
    let id: String

    var body: some View {
        let failure = model.modelDownload.failures[id]
        HStack(alignment: .top, spacing: 14) {
            DownloadIcon(id: id)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: AppModel.modelLabel(id))
                    .font(DS.Font.bodyStrong)
                if let failure {
                    SettingsWarning(failure)
                        .font(DS.Font.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .axLeaf("Stopped.Text.Failure")
                }
                if let held {
                    Text(verbatim: held)
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .axLeaf("Stopped.Text.Held")
                }
            }
            Spacer(minLength: 12)
            Button { model.giveUpModelDownload(id) } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(DS.Color.secondaryText)
            .help("Delete what has come down so far")
            .accessibilityLabel("Delete the unfinished download of \(AppModel.modelLabel(id))")
            .axLeaf("Stopped.Button.Delete")
            Button { model.downloadModel(id) } label: {
                failure == nil ? Text("Resume") : Text("Try Again")
            }
            .axLeaf("Stopped.Button.Resume")
        }
        .padding(.vertical, DS.Spacing.hair)
    }

    private var held: String? {
        guard let here = model.modelDownload.incomplete[id], here.reason == .interrupted, here.heldBytes > 0 else { return nil }
        return DownloadText.stopped(at: here.heldBytes, of: ModelCatalog.shippedVariant(id: id)?.sizeBytes ?? 0)
    }
}

private struct DownloadIcon: View {
    let id: String

    var body: some View {
        if let engine = ModelCatalog.shippedVariant(id: id)?.engineID {
            ModelEngineIcon(engineID: engine)
        } else {
            TintedIconChip(symbol: VoiceCatalog.pack(id: id) == nil ? "sparkles" : DS.Symbol.voice, tint: .secondary, side: 34)
        }
    }
}
