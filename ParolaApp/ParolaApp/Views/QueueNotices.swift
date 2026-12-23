import SwiftUI

/// What the Queue's column says about itself: where transcripts go or went, a pause, files waiting for Resume, files still being checked, files skipped as duplicates.
struct QueueNotices: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let glyphWidth = EntryRowMetrics.rowTextInset - DS.Spacing.regular - DS.Spacing.small

    private var waiting: Int? {
        model.canResumeBatch && !model.batchQueuePaused ? model.batchBuckets.rows(.pending).count : nil
    }

    /// Named only when every finished row went to the same Library folder.
    private var summary: QueueSummary? {
        let done = model.batchJobs.filter { $0.status == .done }
        let homes = Set(done.map(\.folderID))
        let folder = homes.count == 1 ? homes.first.flatMap { $0 }.flatMap { model.libraryFolders.folder(id: $0)?.name } : nil
        return QueueOutcome.summary(jobs: model.batchJobs, exports: model.batchExports, folderName: folder)
    }

    private var destination: String {
        QueueOutcome.destination(
            extensions: model.batchExportPresets.map(\.spec.format.fileExtension),
            folderName: model.queueDefaultFolder.flatMap { model.libraryFolders.folder(id: $0)?.name },
            links: QueueOutcome.QueuedLinks(model.batchBuckets.allRows)
        )
    }

    /// Whether anything stands under the first row, which says where transcripts go.
    private var hasNotices: Bool {
        model.batchQueuePaused || waiting != nil || model.batchCheckingNotice != nil || model.batchDuplicateNotice != nil
            || model.batchModelDownload != nil || model.offeredConversationFiles != nil || model.batchCloudFallbackNotice != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if let summary {
                notice(summary.text, symbol: "checkmark.circle", axID: "Batch.Text.Saved", isFirst: true) {
                    HStack(spacing: DS.Spacing.small) {
                        reveal(summary.reveal)
                        saveToMenu
                    }
                }
            } else {
                notice(destination, symbol: "square.and.arrow.down", axID: "Batch.Text.Destination", isFirst: true) { saveToMenu }
            }
            if let download = model.batchModelDownload {
                notice(
                    String(localized: "Downloading \(download.name) \(Int((download.fraction * 100).rounded())) %"),
                    symbol: nil, axID: "Batch.Text.DownloadingModel"
                ) { EmptyView() }
            }
            if let fallback = model.batchCloudFallbackNotice {
                notice(fallback, symbol: "cloud", axID: "Batch.Text.OnlineServiceFallback") { EmptyView() }
            }
            if model.batchQueuePaused {
                notice(QueueCopy.paused(model.batchBuckets.rows(.pending).count), symbol: "pause.circle", axID: "Batch.Text.Paused") {
                    Button {
                        model.resumeBatchQueue()
                    } label: {
                        Label("Resume", systemImage: "play.fill")
                    }
                    .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
                    .help("Continue transcribing the queued files.")
                    .axLeaf("Batch.Button.ResumeQueue")
                }
            }
            if let waiting {
                notice(QueueCopy.waiting(waiting), symbol: "pause.circle", axID: "Batch.Text.Waiting") {
                    Button {
                        model.resumePendingBatchJobs()
                    } label: {
                        Label("Resume", systemImage: "play.fill")
                    }
                    .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
                    .help("Continue transcribing the queued files.")
                    .axLeaf("Toolbar.Button.Resume")
                }
            }
            if let checking = model.batchCheckingNotice {
                notice(checking, symbol: nil, axID: "Batch.Text.CheckingFiles") { EmptyView() }
            }
            if let duplicates = model.batchDuplicateNotice {
                notice(duplicates, symbol: "doc.on.doc", axID: "Batch.Text.DuplicatesSkipped") { EmptyView() }
            }
            if let offered = model.offeredConversationFiles {
                notice(QueueCopy.conversationOffer(offered.count), symbol: "person.2.wave.2", axID: "Batch.Text.ConversationOffer") {
                    Button("Combine as One Conversation…") { model.combineOfferedFiles() }
                        .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                        .help("Make these files one transcript, each file one speaker.")
                        .axLeaf("Batch.Button.CombineConversation")
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous).fill(DS.Palette.subtleFill))
        .animation(reduceMotion ? nil : DS.Motion.listRows, value: hasNotices)
    }

    /// Beside the sentence it changes.
    private var saveToName: String {
        model.queueDefaultFolder.flatMap { model.libraryFolders.folder(id: $0)?.name } ?? String(localized: "Library")
    }

    private var saveToMenu: some View {
        Menu {
            QueueFolderChoices(
                model: model, current: .some(model.queueDefaultFolder),
                choose: { model.settings.queueSaveToFolder = $0 },
                createFolder: { model.askForNewFolder(.queueDefault) }
            )
        } label: {
            Label(saveToName, systemImage: "folder")
        }
        .labelStyle(.titleAndIcon)
        .filterChip()
        .help("Save to")
        .accessibilityLabel("Save to")
        .accessibilityValue(Text(verbatim: saveToName))
        .axLeaf("Toolbar.Menu.SaveTo")
    }

    @ViewBuilder
    private func reveal(_ groups: [QueueRevealGroup]) -> some View {
        if groups.count == 1, let group = groups.first {
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(group.files)
            }
            .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
            .help(group.folder.path)
            .axLeaf("Batch.Button.RevealInFinder")
        } else if groups.count > 1 {
            Menu {
                ForEach(groups, id: \.folder) { group in
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting(group.files)
                    } label: {
                        Text(verbatim: group.folder.lastPathComponent)
                    }
                    .help(group.folder.path)
                }
            } label: {
                Text("Reveal in Finder")
            }
            .menuStyle(.button)
            .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
            .fixedSize()
            .axLeaf("Batch.Menu.RevealInFinder")
        }
    }

    /// A row of the well: every text starts where the queue's rows start theirs, and the action goes under a text that leaves it no room.
    private func notice<Action: View>(
        _ text: String, symbol: String?, axID: String, isFirst: Bool = false, @ViewBuilder action: () -> Action
    ) -> some View {
        let label = Text(verbatim: text)
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.secondaryText)
            .axLeaf(axID)
        let control = action().lineLimit(1)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Spacing.small) {
                glyph(symbol)
                label
                Spacer(minLength: DS.Spacing.regular)
                control
            }
            HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
                glyph(symbol)
                VStack(alignment: .leading, spacing: DS.Spacing.small) {
                    label
                    control
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: hasNotices ? DS.Layout.inspectorRowHeight : nil, alignment: .leading)
        .padding(.horizontal, DS.Spacing.regular)
        .padding(.vertical, DS.Spacing.small)
        .overlay(alignment: .top) {
            if !isFirst { InspectorHairline() }
        }
        .transition(.opacity)
    }

    /// A notice without a symbol is work under way, so its glyph is a spinner.
    @ViewBuilder
    private func glyph(_ symbol: String?) -> some View {
        if let symbol {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(DS.Color.secondaryText)
                .frame(width: Self.glyphWidth)
                .accessibilityHidden(true)
        } else {
            DSSpinner()
                .frame(width: Self.glyphWidth)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - DS.Spacing.tight }
        }
    }
}
