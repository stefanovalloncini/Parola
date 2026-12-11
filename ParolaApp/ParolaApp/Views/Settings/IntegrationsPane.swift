import SwiftUI
import ParolaCore

struct IntegrationsPane: View {
    @Environment(AppModel.self) private var model
    @State private var confirmingRemoval = false

    private var busy: Bool { model.linkTools.activity != .idle || model.linkTools.ytDlpUpdating }

    var body: some View {
        SettingsForm {
            SettingsSection {
                switch model.linkTools.ytDlpOrigin {
                case .parola?: parolaCopy
                case .system?: systemCopy
                case nil: notSetUp
                }
            }
            SettingHelper(text: "Parola uses these tools only when you transcribe a link. It checks for new versions once a day and installs them, except on a hotspot or in Low Data Mode. A copy you install yourself, with Homebrew for example, comes first.")
        }
        .confirmationDialog(
            "Remove yt-dlp and Deno?",
            isPresented: $confirmingRemoval
        ) {
            Button("Remove from Disk", role: .destructive) { Task.immediate { await model.linkTools.remove() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This frees \(AppFormat.byteSize(model.linkTools.status?.bytesOnDisk ?? 0)). Links from YouTube and other sites won't download until you set them up again. Links to audio and video files keep working.")
        }
        .onAppear { Task.immediate { await model.linkTools.refreshYtDlpStatus() } }
    }

    // MARK: - Parola's copy in use

    @ViewBuilder private var parolaCopy: some View {
        ToolStatusRow(
            name: "yt-dlp",
            description: "Required to transcribe YouTube and other video links. Audio downloads locally; no upload happens.",
            available: true,
            status: copyStatus(version: model.linkTools.ytDlpVersion?.text ?? model.linkTools.status?.ytDlpTag, origin: model.linkTools.ytDlpOriginLabel),
            isStale: model.linkTools.ytDlpIsStale
        )
        ToolStatusRow(
            name: "Deno",
            description: "Runs the scripts YouTube pages need, so yt-dlp can read their audio.",
            available: true,
            status: copyStatus(version: model.linkTools.denoVersionText, origin: model.linkTools.ytDlpOriginLabel),
            isStale: false
        )
        if model.linkTools.ytDlpIsStale {
            Label(
                "This version is more than 90 days old. Downloads from YouTube and other sites may fail until you update it.",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.warningText)
            .fixedSize(horizontal: false, vertical: true)
            .axLeaf("Integrations.Label.StaleWarning.yt-dlp")
        }
        updateControls
        errorLine
    }

    @ViewBuilder private var updateControls: some View {
        HStack(spacing: DS.Spacing.small) {
            Spacer()
            if model.linkTools.activity == .updating {
                ProgressView().controlSize(.small)
                Text(verbatim: LinkToolsController.progressLine(model.linkTools.progress))
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .lineLimit(1)
                    .axLeaf("Integrations.Text.UpdateProgress")
                Button("Cancel") { model.linkTools.cancel() }
                    .axLeaf("Integrations.Button.CancelUpdate")
            } else if let tag = model.linkTools.updateLabel {
                Button("Update to \(tag)") { Task.immediate { await model.linkTools.update() } }
                    .disabled(busy)
                    .axLeaf("Integrations.Button.Update")
            } else {
                if model.linkTools.upToDate {
                    Text("Parola's copies are up to date.")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .axLeaf("Integrations.Text.UpToDate")
                }
                Button {
                    Task.immediate { await model.linkTools.checkForUpdates() }
                } label: {
                    if model.linkTools.checking {
                        Text("Checking…")
                    } else {
                        Text("Check for Updates")
                    }
                }
                .disabled(busy || model.linkTools.checking)
                .axLeaf("Integrations.Button.CheckForUpdates")
            }
            removeButton
        }
    }

    private var removeButton: some View {
        Button("Remove…", role: .destructive) { confirmingRemoval = true }
            .disabled(busy)
            .axLeaf("Integrations.Button.Remove")
    }

    // MARK: - A copy the user installed

    @ViewBuilder private var systemCopy: some View {
        ToolStatusRow(
            name: "yt-dlp",
            description: "Required to transcribe YouTube and other video links. Audio downloads locally; no upload happens.",
            available: true,
            status: copyStatus(version: model.linkTools.ytDlpVersion?.text, origin: model.linkTools.ytDlpOriginLabel),
            isStale: model.linkTools.ytDlpIsStale,
            trailing: { systemUpdateButton }
        )
        if model.linkTools.ytDlpIsStale {
            Label(
                "This version is more than 90 days old. Downloads from YouTube and other sites may fail until you update it.",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.warningText)
            .fixedSize(horizontal: false, vertical: true)
            .axLeaf("Integrations.Label.StaleWarning.yt-dlp")
            switch model.linkTools.ytDlpUpdateRoute {
            case .command(let command)?:
                YtDlpManualUpdate(command: command, axPrefix: "Integrations")
            case .manual?:
                YtDlpManualUpdate(command: nil, axPrefix: "Integrations")
            case .homebrew?, .parola?, nil:
                EmptyView()
            }
        }
        errorLine
        if model.linkTools.status?.hasAnything == true {
            HStack(spacing: DS.Spacing.small) {
                Text("Parola uses your own copy first. It keeps copies of its own as well.")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .axLeaf("Integrations.Text.OwnCopyFirst")
                Spacer()
                removeButton
            }
        }
    }

    @ViewBuilder private var systemUpdateButton: some View {
        if model.linkTools.ytDlpIsStale, case .homebrew? = model.linkTools.ytDlpUpdateRoute {
            Button(action: { Task.immediate { await model.linkTools.updateYtDlp() } }) {
                if model.linkTools.ytDlpUpdating {
                    HStack(spacing: DS.Spacing.snug) {
                        ProgressView().controlSize(.small)
                        Text("Updating…")
                    }
                } else {
                    Label("Update with Homebrew", systemImage: DS.Symbol.update)
                }
            }
            .disabled(model.linkTools.ytDlpUpdating)
            .axLeaf("Integrations.Button.Update.yt-dlp")
            if model.linkTools.ytDlpUpdating {
                Button("Cancel") { model.linkTools.cancelYtDlpUpdate() }
                    .axLeaf("Integrations.Button.CancelUpdate.yt-dlp")
            }
        }
    }

    // MARK: - Nothing yet

    @ViewBuilder private var notSetUp: some View {
        ToolStatusRow(
            name: "yt-dlp",
            description: "Required to transcribe YouTube and other video links. Audio downloads locally; no upload happens.",
            available: false,
            status: String(localized: "Not set up"),
            isStale: false
        )
        LinkToolsSetupCard()
        errorLine
        if model.linkTools.status?.hasAnything == true, model.linkTools.activity == .idle {
            HStack {
                Spacer()
                removeButton
            }
        }
    }

    @ViewBuilder private var errorLine: some View {
        if let error = model.linkTools.errorMessage ?? model.linkTools.ytDlpUpdateError, model.linkTools.setupFailureMessage == nil {
            Text(error)
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.dangerText)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .help(error)
                .axLeaf("Integrations.Text.Error")
        }
    }

    private func copyStatus(version: String?, origin: String?) -> String {
        switch (version, origin) {
        case (let version?, let origin?): String(localized: "\(version) · \(origin)")
        case (let version?, nil): version
        case (nil, let origin?): origin
        case (nil, nil): ""
        }
    }
}

private struct ToolStatusRow<Trailing: View>: View {
    let name: String
    let description: LocalizedStringKey
    let available: Bool
    let status: String
    let isStale: Bool
    @ViewBuilder var trailing: Trailing

    init(
        name: String, description: LocalizedStringKey, available: Bool, status: String, isStale: Bool,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.name = name
        self.description = description
        self.available = available
        self.status = status
        self.isStale = isStale
        self.trailing = trailing()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: statusSymbol)
                    .foregroundStyle(available && !isStale ? DS.Palette.success : DS.Palette.warning)
                Text(verbatim: name).font(DS.Font.bodyStrong)
                Text(verbatim: statusText)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .axLeaf("Integrations.Text.Status.\(name)")
                Spacer()
                trailing
            }
            Text(description)
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var statusSymbol: String {
        if !available { return "exclamationmark.circle.fill" }
        return isStale ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
    }

    private var statusText: String {
        isStale && available ? String(localized: "\(status) — out of date") : status
    }
}

extension ToolStatusRow where Trailing == EmptyView {
    init(name: String, description: LocalizedStringKey, available: Bool, status: String, isStale: Bool) {
        self.init(name: name, description: description, available: available, status: status, isStale: isStale) {
            EmptyView()
        }
    }
}

struct YtDlpManualUpdate: View {
    let command: String?
    let axPrefix: String

    var body: some View {
        if let command {
            commandBlock(command)
        } else {
            Text("Update yt-dlp with the tool you installed it with.")
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .axLeaf("\(axPrefix).Text.YtDlpUpdateManual")
        }
    }

    private func commandBlock(_ command: String) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            Text("Update it in Terminal with this command:")
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
            HStack(spacing: DS.Spacing.small) {
                Text(verbatim: command)
                    .font(DS.Font.mono)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .axLeaf("\(axPrefix).Text.YtDlpUpdateCommand")
                Button("Copy Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
                .axLeaf("\(axPrefix).Button.CopyYtDlpUpdateCommand")
            }
        }
    }
}
