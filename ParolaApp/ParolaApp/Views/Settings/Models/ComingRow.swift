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

/// A download that ended without its model, or that an earlier launch left unfinished: what it is, why, and the way on.
@MainActor
struct StoppedDownload: Identifiable {
    let id: String
    let title: String
    let bytes: Int64
    var incomplete: IncompleteModel?
    var failure: String?
    /// Voices come down one at a time.
    var waitsForAnotherVoice = false
    let resume: () -> Void
    let delete: () -> Void

    /// The speech models in the catalog's order, then everything else that comes down to stay.
    static func all(in model: AppModel) -> [StoppedDownload] {
        let downloads = model.modelDownload, language = model.localModels, voices = model.voiceDownloads
        return downloads.stoppedIDs.map { id in
            StoppedDownload(
                id: id, title: AppModel.modelLabel(id), bytes: ModelCatalog.shippedVariant(id: id)?.sizeBytes ?? 0,
                incomplete: downloads.incomplete[id], failure: downloads.failures[id],
                resume: { model.downloadModel(id) }, delete: { model.giveUpModelDownload(id) }
            )
        } + downloads.speakers.stopped.map { speaker in
            StoppedDownload(
                id: speaker.id, title: SpeakerModelDownloads.title(of: speaker), bytes: speaker.sizeBytes,
                incomplete: downloads.speakers.incomplete[speaker], failure: downloads.speakers.failures[speaker],
                resume: { downloads.speakers.start(speaker) }, delete: { downloads.speakers.delete(speaker) }
            )
        } + language.stopped.map { local in
            StoppedDownload(
                id: local.id, title: local.displayName, bytes: local.sizeBytes,
                incomplete: language.incomplete[local.id], failure: language.failures[local.id],
                resume: { language.download(local) }, delete: { language.delete(local) }
            )
        } + voices.stopped.map { pack in
            StoppedDownload(
                id: pack.id, title: ReadAloudVoices.packTitle(pack), bytes: pack.sizeBytes, incomplete: voices.incomplete[pack.id],
                waitsForAnotherVoice: voices.isBusy,
                resume: { model.resumeVoiceDownload(pack.id) }, delete: { Task { await model.deleteVoicePack(pack.id) } }
            )
        }
    }

    var action: String {
        if failure != nil { return String(localized: "Try Again") }
        switch incomplete?.reason {
        case .damaged: return String(localized: "Repair")
        case .outdated: return String(localized: "Update")
        case .interrupted, nil: return String(localized: "Resume")
        }
    }

    /// How much is here, or what is wrong with it.
    var state: String? {
        guard let incomplete else { return nil }
        guard incomplete.reason == .interrupted else { return DownloadText.repairNote(incomplete.reason) }
        return incomplete.heldBytes > 0 ? DownloadText.stopped(at: incomplete.heldBytes, of: bytes) : nil
    }
}

struct StoppedRow: View {
    let download: StoppedDownload

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            DownloadIcon(id: download.id)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: download.title)
                    .font(DS.Font.bodyStrong)
                if let failure = download.failure {
                    SettingsWarning(failure)
                        .font(DS.Font.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .axLeaf("Stopped.Text.Failure")
                }
                if let state = download.state {
                    Text(verbatim: state)
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .axLeaf("Stopped.Text.Held")
                }
            }
            Spacer(minLength: 12)
            StoppedDeleteButton(download: download, leaf: "Stopped.Button.Delete")
            Button(action: download.resume) { Text(verbatim: download.action) }
                .disabled(download.waitsForAnotherVoice)
                .help(download.waitsForAnotherVoice ? Text("Wait for the other voice to finish downloading.") : Text(""))
                .axLeaf("Stopped.Button.Resume")
        }
        .padding(.vertical, DS.Spacing.hair)
    }
}

struct StoppedDeleteButton: View {
    let download: StoppedDownload
    let leaf: String

    var body: some View {
        Button(action: download.delete) {
            Image(systemName: "trash")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(DS.Color.secondaryText)
        .help("Delete what has come down so far")
        .accessibilityLabel("Delete the unfinished download of \(download.title)")
        .axLeaf(leaf)
    }
}

private struct DownloadIcon: View {
    let id: String

    var body: some View {
        if let engine = ModelCatalog.shippedVariant(id: id)?.engineID {
            ModelEngineIcon(engineID: engine)
        } else {
            TintedIconChip(symbol: symbol, tint: .secondary, side: 34)
        }
    }

    private var symbol: String {
        if SpeakerModel(rawValue: id) != nil { return DS.Symbol.people }
        return VoiceCatalog.pack(id: id) == nil ? "sparkles" : DS.Symbol.voice
    }
}
