import SwiftUI

/// What the Queue's column says about itself: where transcripts go or went, a pause, files waiting for Resume, files still being checked, files skipped as duplicates.
struct QueueNotices: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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

    var body: some View {
        let hasNotices = model.batchQueuePaused || waiting != nil || model.batchCheckingNotice != nil || model.batchDuplicateNotice != nil
            || model.batchModelDownload != nil || model.offeredConversationFiles != nil || model.batchCloudFallbackNotice != nil
        VStack(spacing: DS.Spacing.small) {
            if let summary {
                notice(summary.text, symbol: "checkmark.circle", axID: "Batch.Text.Saved") {
                    reveal(summary.reveal)
                }
            } else {
                notice(destination, symbol: "square.and.arrow.down", axID: "Batch.Text.Destination") { EmptyView() }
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
        .animation(reduceMotion ? nil : DS.Motion.listRows, value: hasNotices)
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

    /// A well row at the top of the column; a checking notice has no glyph, because its spinner is one.
    private func notice<Action: View>(
        _ text: String, symbol: String?, axID: String, @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(spacing: DS.Spacing.small) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(DS.Color.secondaryText)
                    .accessibilityHidden(true)
            } else {
                DSSpinner()
            }
            Text(verbatim: text)
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .axLeaf(axID)
            Spacer(minLength: DS.Spacing.regular)
            action()
        }
        .padding(.horizontal, DS.Spacing.regular)
        .padding(.vertical, DS.Spacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous).fill(DS.Palette.subtleFill))
        .transition(.opacity)
    }
}
