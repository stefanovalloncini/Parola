import SwiftUI
import ParolaCore

/// A download's bar, how far it is, and its Pause and Cancel, the same wherever one shows.
struct DownloadProgress: View {
    let download: Download
    let lane: DownloadLane
    let leaf: String

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.hair) {
            HStack(spacing: DS.Spacing.small) {
                DSProgressBar(value: download.fraction, fill: isMoving ? nil : DS.Color.secondaryText)
                pauseButton
                button("Cancel this download", symbol: "xmark.circle.fill", leaf: "CancelDownload") { lane.cancel(download.id) }
                    .accessibilityLabel("Cancel download of \(download.title)")
            }
            HStack(spacing: DS.Spacing.small) {
                Text(verbatim: DownloadText.line(for: download))
                    .monospacedDigit()
                    .foregroundStyle(DS.Color.secondaryText)
                    .lineLimit(1)
                    .axLeaf("\(leaf).Text.DownloadStatus")
                DownloadAnywayButton(download: download, lane: lane)
            }
            .font(DS.Font.secondary)
        }
    }

    private var isMoving: Bool { download.state == .running }

    @ViewBuilder
    private var pauseButton: some View {
        if download.state == .paused || download.state == .offline || download.state == .retrying {
            button("Go on with this download", symbol: "play.circle.fill", leaf: "ResumeDownload") { lane.resume(download.id) }
                .accessibilityLabel("Resume download of \(download.title)")
        } else {
            button("Pause this download", symbol: "pause.circle.fill", leaf: "PauseDownload") { lane.pause(download.id) }
                .accessibilityLabel("Pause download of \(download.title)")
        }
    }

    private func button(_ help: LocalizedStringKey, symbol: String, leaf name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).foregroundStyle(DS.Color.secondaryText)
        }
        .buttonStyle(.borderless)
        .help(help)
        .axLeaf("\(leaf).Button.\(name)")
    }
}

/// The way on for a download that waits for Wi-Fi; nothing for any other.
struct DownloadAnywayButton: View {
    let download: Download
    let lane: DownloadLane

    var body: some View {
        if download.state == .metered {
            Button("Download Anyway") { lane.useAnyLine(download.id) }
                .buttonStyle(.link)
                .help("Uses the connection you have now, a hotspot or one in Low Data Mode")
                .axLeaf("Download.Button.Anyway")
        }
    }
}
