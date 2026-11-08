import SwiftUI

/// What the Queue's column says about itself: files waiting for Resume, files still being checked, files skipped as duplicates.
struct QueueNotices: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var waiting: Int? {
        model.canResumeBatch ? model.batchBuckets.rows(.pending).count : nil
    }

    var body: some View {
        let hasNotices = waiting != nil || model.batchCheckingNotice != nil || model.batchDuplicateNotice != nil
            || model.batchModelDownload != nil
        VStack(spacing: DS.Spacing.small) {
            if let download = model.batchModelDownload {
                notice(
                    String(localized: "Downloading \(download.name) \(Int((download.fraction * 100).rounded())) %"),
                    symbol: nil, axID: "Batch.Text.DownloadingModel"
                ) { EmptyView() }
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
        }
        .animation(reduceMotion ? nil : DS.Motion.listRows, value: hasNotices)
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
                ProgressView()
                    .controlSize(.small)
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
