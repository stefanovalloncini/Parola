import SwiftUI

/// A well the route keeps behind: a failed run shouldn't cost the user the library.
struct ErrorBanner: View {
    let message: String
    /// A failed take on its Stage: Retry, Reveal in Finder and Dismiss act on the take, and nothing a file or link run left behind shows.
    var take: RecordingSession?
    // Optional: AppKit can build a List cell after SwiftUI tore the List down, and a required read traps "No Observable object of type AppModel found".
    @Environment(AppModel.self) private var model: AppModel?

    private var canRetry: Bool {
        guard let take else { return model?.canRetryFailedTranscription == true }
        return take.failure != nil
    }

    private var brokenModel: String? {
        guard let take else { return model?.failedModelLoad }
        return take.brokenModel
    }

    private var failedName: String? {
        guard let take else { return model?.failedSourceName }
        return take.failure?.title
    }

    var body: some View {
        let offer = take == nil ? model?.ytDlpUpdateOffer ?? .none : .none
        let updateLeads = offer == .update || offer == .updating
        HStack(alignment: .top, spacing: DS.Spacing.regular) {
            chip
            VStack(alignment: .leading, spacing: DS.Spacing.tight) {
                title
                    .font(DS.Font.heading)
                    .foregroundStyle(DS.Color.primaryText)
                    .lineLimit(2)
                Text(AppModel.errorDetail(from: message))
                    .font(DS.Font.body)
                    .foregroundStyle(DS.Color.secondaryText)
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .help(AppModel.errorDetail(from: message))
                if take?.permissionMayBeStale == true, !message.hasSuffix(FailureText.staleGrant()) {
                    Text(verbatim: FailureText.staleGrant())
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .axLeaf("Error.Text.PermissionMayBeStale")
                }
                ytDlpStatus(offer)
                toolsSetUp
                HStack(spacing: DS.Spacing.small) {
                    if updateLeads {
                        updateButton(updating: offer == .updating)
                    }
                    if let permission = take?.missingPermission {
                        Button("Open System Settings…") { permission.openSettings() }
                            .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
                            .axLeaf("Error.Button.OpenSystemSettings")
                        if take?.permissionMayBeStale == true {
                            Button("Reset and ask again") { Task { await model?.resetAndAskAgain(permission.privacyService) } }
                                .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                                .axLeaf("Error.Button.ResetPermission")
                        }
                    }
                    if let brokenModel {
                        Button("Download Again") { downloadAgain(brokenModel) }
                            .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
                            .axLeaf("Error.Button.DownloadAgain")
                    }
                    if canRetry, !showsSetupCard {
                        Button("Retry") { retry() }
                            .buttonStyle(DSPillButtonStyle(kind: updateLeads || brokenModel != nil ? .secondary : .primary, size: .compact))
                            .disabled(offer == .updating)
                            .axLeaf("Error.Button.Retry")
                    }
                    if revealsInFinder {
                        Button("Reveal in Finder") { reveal() }
                            .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                            .axLeaf("Error.Button.RevealInFinder")
                    }
                    Button("Dismiss") { dismiss() }
                        .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                        .axLeaf("Error.Button.Dismiss")
                }
                .padding(.top, DS.Spacing.regular - DS.Spacing.tight)
            }
            Spacer(minLength: 0)
        }
        .padding(DS.Spacing.medium)
        // Without a width floor the message wraps per character when asked for its ideal size, and the route's height explodes.
        .frame(minWidth: MainWindowLayout.narrowestPaneWidth, maxWidth: .infinity, alignment: .leading)
        .wellBackground()
    }

    /// Amber when the recording is safe and only its words failed; red when something was lost.
    private var chip: some View {
        let tint = take?.failedWhile == .transcribing ? DS.Palette.warning : DS.Color.danger
        return Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 28, height: 28)
            .background(Circle().fill(tint.opacity(0.12)))
            .accessibilityHidden(true)
    }

    private var failedForMissingTools: Bool {
        take == nil && model?.failedLinkDownload?.reason == .toolMissing
    }

    private var showsSetupCard: Bool {
        failedForMissingTools && model?.linkTools.ytDlpAvailable == false
    }

    /// The card while the tools are missing; once they are there, a line that says Retry will work now.
    @ViewBuilder private var toolsSetUp: some View {
        if let model, failedForMissingTools {
            if model.linkTools.ytDlpAvailable {
                Label {
                    Text("Link downloads are set up.")
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.Palette.success)
                }
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .axLeaf("Error.Label.LinkToolsReady")
            } else {
                LinkToolsSetupCard().environment(model)
            }
        }
    }

    @ViewBuilder private func ytDlpStatus(_ offer: AppModel.YtDlpUpdateOffer) -> some View {
        switch offer {
        case .updated(let version):
            Label {
                Text("Updated yt-dlp to \(version).")
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.Palette.success)
            }
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.secondaryText)
            .axLeaf("Error.Label.YtDlpUpdated")
        case .command(let command):
            YtDlpManualUpdate(command: command, axPrefix: "Error")
                .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
        case .manual:
            YtDlpManualUpdate(command: nil, axPrefix: "Error")
        case .update:
            if let error = model?.linkTools.ytDlpUpdateError {
                Text(error)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.dangerText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .help(error)
                    .axLeaf("Error.Text.YtDlpUpdateError")
            }
        case .none, .updating:
            EmptyView()
        }
    }

    private func updateButton(updating: Bool) -> some View {
        Button { model?.linkTools.updateYtDlp() } label: {
            if updating {
                HStack(spacing: DS.Spacing.snug) {
                    ProgressView().controlSize(.small)
                    Text("Updating yt-dlp…")
                }
            } else {
                Label("Update yt-dlp", systemImage: DS.Symbol.update)
            }
        }
        .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
        .disabled(updating)
        .axLeaf("Error.Button.UpdateYtDlp")
    }

    /// A failed take is in the library once its failure saved it, and Finder can point at its entry.
    nonisolated static func revealsTakeInFinder(_ take: RecordingSession) -> Bool {
        take.failure?.save != nil
    }

    private var revealsInFinder: Bool {
        guard let take else { return model?.failedFileURL != nil }
        return Self.revealsTakeInFinder(take)
    }

    private func reveal() {
        if take == nil { model?.revealFailedFile() } else { model?.revealFailedTake() }
    }

    private var title: Text {
        if let take, let failed = Self.takeTitle(failedWhile: take.failedWhile) { return Text(verbatim: failed) }
        return Text(verbatim: Self.title(failed: failedName))
    }

    static func title(failed name: String?) -> String {
        guard let name, !name.isEmpty else { return String(localized: "Something went wrong") }
        return String(localized: "Couldn't transcribe \(name)")
    }

    /// A take that failed before its transcription began says what went wrong with the recording itself.
    nonisolated static func takeTitle(failedWhile: RecordingSession.FailedWhile?, bundle: Bundle = .main) -> String? {
        switch failedWhile {
        case .starting: String(localized: "Couldn't start the recording", bundle: bundle)
        case .recording: String(localized: "The recording stopped", bundle: bundle)
        case .transcribing, nil: nil
        }
    }

    private func retry() {
        if take == nil { model?.retryFailedTranscription() } else { model?.retryFailedTake() }
    }

    private func dismiss() {
        if take == nil { model?.dismissError() } else { model?.dismissTakeFailure() }
    }

    /// A take's audio is already in the library, so its Stage gives way to the download.
    private func downloadAgain(_ name: String) {
        if take != nil { model?.dismissTakeFailure() }
        model?.downloadModelAgain(name)
    }
}

extension RecordingSession.Permission {
    @MainActor func openSettings() {
        switch self {
        case .microphone: openMicrophonePrivacySettings()
        case .screenRecording: SystemCapturePermissions.openSystemSettings(pane: "Privacy_ScreenCapture")
        case .systemAudioRecording: SystemCapturePermissions.openSystemSettings(pane: "Privacy_AudioCapture")
        }
    }
}
