import SwiftUI
import ParolaCore

/// What a job says about itself: one line of status, wherever the job is rendered.
enum BatchJobStatus {
    static func text(
        status: BatchJob.Status, progress: Double, error: String?, segmentCount: Int, check: BatchJobCheck? = nil,
        exportFailure: String? = nil, slowedForCall: Bool = false
    ) -> String {
        let line = plainText(
            status: status, progress: progress, error: error, segmentCount: segmentCount, check: check, exportFailure: exportFailure
        )
        guard slowedForCall, status == .transcribing else { return line }
        return String(localized: "\(line) · Slowed down during your call")
    }

    private static func plainText(
        status: BatchJob.Status, progress: Double, error: String?, segmentCount: Int, check: BatchJobCheck?,
        exportFailure: String?
    ) -> String {
        switch status {
        case .pending:
            return String(localized: "Queued")
        case .transcribing where check == .download:
            guard progress >= 0.01 else { return String(localized: "Downloading audio…") }
            return String(localized: "Downloading audio · \(AppFormat.percent(progress))")
        case .transcribing where check == .signOffs:
            guard progress >= 0.01 else { return String(localized: "Checking the endings…") }
            return String(localized: "Checking the endings · \(AppFormat.percent(progress))")
        case .transcribing where check == .mixing:
            guard progress >= 0.01 else { return String(localized: "Mixing the tracks…") }
            return String(localized: "Mixing the tracks · \(AppFormat.percent(progress))")
        case .transcribing where check == .languages:
            guard progress >= 0.01 else { return String(localized: "Checking for other languages…") }
            return String(localized: "Checking for other languages · \(AppFormat.percent(progress))")
        case .transcribing:
            // Under a percent the rounding would print "0%", which reads as stuck rather than starting.
            guard progress >= 0.01 else { return String(localized: "Transcribing…") }
            return String(localized: "Transcribing · \(AppFormat.percent(progress))")
        case .cancelled:
            return String(localized: "Canceled")
        case .failed:
            guard let error, !error.isEmpty else { return String(localized: "Failed") }
            return AppModel.errorDetail(from: FailureText.reason(error))
        case .done:
            if let exportFailure { return String(localized: "Completed · \(exportFailure)") }
            return String(localized: "Completed · \(SegmentCount.label(segmentCount))")
        }
    }

    /// "3 tracks": what a conversation's row says beside its status.
    static func tracks(_ count: Int, bundle: Bundle = .main) -> String {
        String(localized: "\(count) tracks", bundle: bundle)
    }

    /// "· 3 tracks": the track count as the row draws it after the status.
    static func tracksAfterStatus(_ count: Int, bundle: Bundle = .main) -> String {
        "· " + tracks(count, bundle: bundle)
    }

    static func symbol(for status: BatchJob.Status, exportFailed: Bool = false) -> String? {
        if status == .done, exportFailed { return "exclamationmark.triangle.fill" }
        switch status {
        case .pending: return "clock"
        case .transcribing: return nil
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .cancelled: return "xmark.circle"
        }
    }

    /// The glyph carries the state's colour; the words stay quiet except while a job runs.
    @MainActor static func tint(for status: BatchJob.Status, exportFailed: Bool = false) -> Color {
        if status == .done, exportFailed { return DS.Color.warningText }
        switch status {
        case .pending: return DS.Color.secondaryText
        case .transcribing: return DS.Color.accentInk
        case .done: return DS.Color.successText
        case .failed: return DS.Color.dangerText
        case .cancelled: return DS.Color.secondaryText
        }
    }

    @MainActor static func textTint(for status: BatchJob.Status) -> Color {
        status == .transcribing ? DS.Color.accentInk : DS.Color.secondaryText
    }

    /// Only a job that is actually running: a bar under "Queued" reads as work that has started.
    static func showsProgress(_ status: BatchJob.Status) -> Bool {
        status == .transcribing
    }
}

/// What a row's ✕ means: a running file is cancelled, a waiting one is removed.
struct JobCancelAction: Equatable {
    /// A localization key, kept as a String so the action stays Sendable and the row's `==` can read it.
    let help: String
    let axID: String

    static func oneJob(status: BatchJob.Status) -> JobCancelAction {
        JobCancelAction(help: status == .transcribing ? "Cancel" : "Remove", axID: "Row.Button.Cancel")
    }

    @MainActor
    func run(for id: BatchJob.ID, in model: AppModel) {
        model.cancelBatchJob(id)
    }
}

enum JobRowMetrics {
    /// Fixed in every state, so a job starting or ending never moves the rows around it.
    static let height: CGFloat = 64
    static let progressHeight: CGFloat = 3
}

/// The one row a batch job draws: Equatable on what it draws, so a re-render skips unchanged jobs.
struct JobRow: View, Equatable {
    let id: BatchJob.ID
    let url: URL
    let name: String
    let status: BatchJob.Status
    let error: String?
    let segmentCount: Int
    let isSelected: Bool
    /// The last row of its group, with no row under it to be parted from.
    let endsGroup: Bool
    let cancel: JobCancelAction?
    let folderID: UUID?
    let exports: BatchJobExports?
    /// A conversation's one job says how many files it runs.
    let trackCount: Int?
    /// The model the file runs on when it isn't the default one.
    let modelID: String?
    /// The online service the file's audio goes to, in place of a model, and where that puts the audio.
    let serviceName: String?
    let serviceHelp: String?
    /// The language and exports the file was queued with, in place of the settings.
    let choices: BatchJobChoices?

    // Optional: AppKit can build a List cell after SwiftUI tore the List down, and a required read traps "No Observable object of type AppModel found".
    @Environment(AppModel.self) private var model: AppModel?
    @Environment(\.backgroundProminence) private var backgroundProminence
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.displayScale) private var displayScale
    @Environment(RowHover.self) private var hover: RowHover?
    @State private var ownHover = false

    init(
        job: BatchJob, isSelected: Bool = false, endsGroup: Bool = false, cancel: JobCancelAction? = nil, exports: BatchJobExports? = nil,
        serviceName: String? = nil, serviceHelp: String? = nil, choices: BatchJobChoices? = nil
    ) {
        self.id = job.id
        self.url = job.url
        self.name = job.displayName
        self.status = job.status
        self.error = job.error
        self.segmentCount = job.segmentCount ?? job.transcript?.segments.count ?? 0
        self.isSelected = isSelected
        self.endsGroup = endsGroup
        self.cancel = cancel
        self.folderID = job.folderID
        self.exports = exports
        self.trackCount = job.tracks?.count
        self.modelID = job.model
        self.serviceName = serviceName
        self.serviceHelp = serviceHelp
        self.choices = choices
    }

    nonisolated static func == (lhs: JobRow, rhs: JobRow) -> Bool {
        lhs.id == rhs.id && lhs.url == rhs.url && lhs.name == rhs.name && lhs.status == rhs.status && lhs.error == rhs.error
            && lhs.segmentCount == rhs.segmentCount && lhs.isSelected == rhs.isSelected && lhs.cancel == rhs.cancel
            && lhs.folderID == rhs.folderID && lhs.exports == rhs.exports && lhs.trackCount == rhs.trackCount
            && lhs.modelID == rhs.modelID && lhs.serviceName == rhs.serviceName && lhs.serviceHelp == rhs.serviceHelp && lhs.choices == rhs.choices
            && lhs.endsGroup == rhs.endsGroup
    }

    private var exportFailure: String? {
        exports.flatMap { QueueOutcome.exportFailure($0) }
    }

    private var exportedFiles: [URL] { exports?.written ?? [] }

    private var onAccent: Bool {
        DS.onAccent(isSelected: isSelected, prominence: backgroundProminence)
    }

    private var title: String { model?.batchReruns[id]?.title ?? name }

    /// The list tracks the one row the pointer is on, so a row scrolled or moved from under a still pointer lets go; alone, a row tracks itself.
    private var isHovering: Bool {
        hover.map { $0.flag(for: id.uuidString).isOn } ?? ownHover
    }

    private var progressBox: BatchJobProgress {
        model?.batchProgress.box(for: id) ?? BatchJobProgress()
    }

    /// Declaring the height keeps NSTableView off its uncached automatic-row-height path; accessibility sizes outgrow it, so they go back to measuring.
    private var rowHeight: CGFloat? {
        typeSize.isAccessibilitySize ? nil : JobRowMetrics.height
    }

    var body: some View {
        HStack(spacing: DS.Spacing.regular) {
            EntryTile(kind: url.isWebLink ? .web : EntrySourceKind(url: url), onAccent: onAccent)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                    .font(DS.Font.heading)
                    .foregroundStyle(onAccent ? DS.Color.onAccent : DS.Color.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(url.isWebLink ? url.absoluteString : url.lastPathComponent)
                statusLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actionSlot
        }
        .frame(minHeight: JobRowMetrics.height)
        .frame(height: rowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, DS.Spacing.small)
        .overlay(alignment: .bottom) { bottomEdge }
        .rowChrome(selected: isSelected, hovered: isHovering, selection: .native)
        .onHover { inside in
            guard let hover else { ownHover = inside; return }
            if inside { hover.enter(id.uuidString) } else { hover.leave(id.uuidString) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(title), \(spokenStatus)"))
    }

    private var spokenStatus: String {
        var text = BatchJobStatus.text(
            status: status, progress: 0, error: error, segmentCount: segmentCount, exportFailure: exportFailure
        )
        if let trackCount { text += ", " + BatchJobStatus.tracks(trackCount) }
        if let serviceName {
            text += ", " + serviceName
        } else if let modelID {
            text += ", " + AppModel.modelLabel(modelID)
        }
        if let language = choices?.language { text += ", " + Self.languageLabel(language) }
        if status != .done, let exportsLabel = choices.flatMap(Self.exportsLabel) { text += ", " + exportsLabel }
        guard exportFailure == nil, let exports, let files = QueueOutcome.besideFile(exports) else { return text }
        return "\(text), \(files)"
    }

    private var statusLine: some View {
        HStack(spacing: DS.Spacing.tight) {
            if let symbol = BatchJobStatus.symbol(for: status, exportFailed: exportFailure != nil) {
                Image(systemName: symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(
                        onAccent ? DS.Color.onAccentSecondary : BatchJobStatus.tint(for: status, exportFailed: exportFailure != nil)
                    )
            }
            JobStatusText(
                status: status,
                error: error,
                segmentCount: segmentCount,
                progress: progressBox,
                exportFailure: exportFailure,
                exportFailureReason: exports?.failure
            )
            .foregroundStyle(onAccent ? DS.Color.onAccentSecondary : BatchJobStatus.textTint(for: status))
            if let trackCount {
                Text(verbatim: BatchJobStatus.tracksAfterStatus(trackCount))
                    .font(DS.Font.secondary)
                    .foregroundStyle(onAccent ? DS.Color.onAccentSecondary : DS.Color.secondaryText)
                    .lineLimit(1)
                    .fixedSize()
            }
            if exportFailure == nil, let files = exports?.writtenExtensions {
                ForEach(files, id: \.self) { BatchFormatChip(extension: $0) }
            }
            destinationTag
            if let serviceName {
                tag(ModelEngineIcon.symbol(for: .cloud), serviceName)
                    .help(serviceHelp ?? String(localized: "\(serviceName) · sends the audio off this Mac"))
            } else if let modelID {
                tag(DS.Symbol.speechModel, AppModel.modelLabel(modelID))
                    .help("Model")
            }
            if let language = choices?.language {
                tag("character.bubble", Self.languageLabel(language))
                    .help("Language")
            }
            if status != .done, let choices, let exportsLabel = Self.exportsLabel(choices) {
                tag("square.and.arrow.up", exportsLabel)
                    .help(Self.exportsHelp(choices))
            }
        }
    }

    static func languageLabel(_ code: String) -> String {
        code.isEmpty ? String(localized: "Auto-detect") : SupportedLanguages.displayName(for: code)
    }

    /// The formats a file writes, or where it writes the queue's when only the folder was chosen.
    static func exportsLabel(_ choices: BatchJobChoices) -> String? {
        if let formats = choices.exportFormats {
            guard !formats.isEmpty else { return String(localized: "No exports") }
            return formats.map { $0.rawValue.uppercased() }.joined(separator: ", ")
        }
        return choices.exportFolder?.lastPathComponent
    }

    static func exportsHelp(_ choices: BatchJobChoices) -> String {
        guard let folder = choices.exportFolder else { return String(localized: "Exports go next to the file") }
        return String(localized: "Exports go to \(folder.path)")
    }

    @ViewBuilder
    private var destinationTag: some View {
        if let model, BatchJob.canChangeFolder(status: status, isRerun: model.batchReruns[id] != nil) {
            Menu {
                QueueFolderChoices(
                    model: model, current: .some(destinationFolder?.id),
                    choose: { model.setBatchJobsFolder([id], to: $0) },
                    createFolder: { model.askForNewFolder(.batchJobs([id])) }
                )
            } label: {
                destinationLabel(destinationFolder?.name ?? String(localized: "Library"))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(destinationFolder.flatMap { model.libraryFolders.path(of: $0.id) } ?? String(localized: "Save to"))
            .axLeaf("Row.Menu.SaveTo")
        } else if let folder = destinationFolder {
            destinationLabel(folder.name)
                .help(model?.libraryFolders.path(of: folder.id) ?? folder.name)
        }
    }

    private func destinationLabel(_ name: String) -> some View {
        tag("folder", name)
    }

    private func tag(_ symbol: String, _ name: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 10))
            Text(verbatim: name).lineLimit(1)
        }
        .font(DS.Font.secondary)
        .foregroundStyle(onAccent ? DS.Color.onAccentSecondary : DS.Color.secondaryText)
        .padding(.leading, DS.Spacing.small - DS.Spacing.tight)
    }

    private var destinationFolder: LibraryFolder? {
        folderID.flatMap { model?.libraryFolders.folder(id: $0) }
    }

    /// The bar takes the place a finished row's hairline has, and the hairline steps aside for it, for a hover and for a selection.
    @ViewBuilder
    private var bottomEdge: some View {
        if BatchJobStatus.showsProgress(status) {
            JobProgressBar(progress: progressBox, onAccent: onAccent)
                .padding(.leading, DS.Spacing.small + EntryRowMetrics.rowTextInset)
                .padding(.trailing, DS.Spacing.small)
        } else {
            Rectangle()
                .fill(DS.Palette.divider.opacity(isSelected || isHovering || endsGroup ? 0 : 1))
                .frame(height: 1 / displayScale)
                .padding(.leading, DS.Spacing.small + EntryRowMetrics.rowTextInset)
                .padding(.trailing, DS.Spacing.small)
        }
    }

    private var revealsAction: Bool { isHovering || isSelected }

    /// Always there, so nothing shifts when the control fades in over it.
    private var actionSlot: some View {
        ZStack {
            if revealsAction {
                HStack(spacing: DS.Spacing.tight) {
                    ForEach(rowActions, id: \.axID) { action in
                        Button(action: action.run) {
                            RowActionGlyph(systemImage: action.symbol, onAccent: onAccent)
                        }
                        .buttonStyle(.plain)
                        .help(action.help)
                        .accessibilityLabel(Text(action.help))
                        .axLeaf(action.axID)
                    }
                }
                .transition(.opacity)
            }
        }
        .frame(width: slotWidth, height: RowActionSlot.height, alignment: .trailing)
        .animation(reduceMotion ? nil : DS.Motion.rowState, value: revealsAction)
    }

    private struct RowAction {
        let help: LocalizedStringKey
        let symbol: String
        let axID: String
        let run: () -> Void
    }

    /// Sized by the state, not the hover, so a finished row with files keeps its wider slot whether or not it shows.
    private var slotWidth: CGFloat {
        let count = CGFloat(max(rowActions.count, 1))
        return count * RowActionSlot.width + (count - 1) * DS.Spacing.tight
    }

    private var rowActions: [RowAction] {
        switch status {
        case .pending, .transcribing:
            guard let cancel else { return [] }
            return [RowAction(help: LocalizedStringKey(cancel.help), symbol: "xmark", axID: cancel.axID) {
                if let model { cancel.run(for: id, in: model) }
            }]
        case .failed, .cancelled:
            return [RowAction(help: "Retry", symbol: "arrow.clockwise", axID: "Row.Button.Retry") {
                model?.retryBatchJob(id)
            }]
        case .done:
            let open = RowAction(help: "Open", symbol: "doc.text", axID: "Row.Button.Open") {
                _ = model?.openBatchJobTranscript(id)
            }
            let files = exportedFiles
            guard !files.isEmpty else { return [open] }
            let reveal = RowAction(help: "Reveal in Finder", symbol: "folder", axID: "Row.Button.RevealInFinder") {
                NSWorkspace.shared.activateFileViewerSelecting(files)
            }
            return [reveal, open]
        }
    }
}

/// The only views that read a job's progress, so a tick re-renders them and not the row around them.
private struct JobStatusText: View {
    let status: BatchJob.Status
    let error: String?
    let segmentCount: Int
    let progress: BatchJobProgress
    var exportFailure: String?
    var exportFailureReason: String?

    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        let text = BatchJobStatus.text(
            status: status,
            progress: status == .transcribing ? progress.fraction : 0,
            error: error,
            segmentCount: segmentCount,
            check: progress.check,
            exportFailure: exportFailure,
            slowedForCall: model?.runsSlowedForCall ?? false
        )
        Text(verbatim: text)
            .font(DS.Font.secondary)
            .monospacedDigit()
            .contentTransition(.numericText())
            .lineLimit(1)
            .truncationMode(.tail)
            .modifier(OptionalHelp(help: status == .failed ? text : exportFailureReason))
    }
}

private struct JobProgressBar: View {
    let progress: BatchJobProgress
    let onAccent: Bool

    var body: some View {
        DSProgressBar(
            value: progress.fraction > 0 ? progress.fraction : nil,
            fill: onAccent ? DS.Color.onAccent : nil,
            height: JobRowMetrics.progressHeight
        )
    }
}
