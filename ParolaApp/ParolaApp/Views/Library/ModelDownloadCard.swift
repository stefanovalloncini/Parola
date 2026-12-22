import SwiftUI
import ParolaCore

/// Home's lower corner: the more accurate model Parola suggests, then its download, then word that it is here.
struct ModelDownloadCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 320
    private static let arrivalSeconds: Double = 5

    private var download: ModelDownload { model.modelDownload }

    /// Nil until the scan has said which models are here, and while a run or a notice has the person's attention.
    private var offeredID: String? {
        guard !model.availableModels.isEmpty, model.exportNotice == nil, model.downloadBlockedReason == nil else { return nil }
        let downloaded = model.availableModels.filter { $0.isInstalled && ModelCatalog.variant(id: $0.name)?.engineID != .appleSpeech }
        return download.offer(selected: model.settings.selectedModel, downloaded: downloaded.map(\.name))
    }

    var body: some View {
        let offered = offeredID
        Group {
            if let running = download.running {
                RunningDownload(running: running, writer: model.settings.selectedModel) { model.cancelModelDownload() }
            } else if let arrived = download.arrivedID {
                arrival(arrived)
            } else if let offered {
                offer(offered)
            }
        }
        // A notice stands at the foot of the page, so a download's card makes room above it.
        .padding(.bottom, model.exportNotice == nil ? 0 : DS.Spacing.large * 2)
        .animation(reduceMotion ? DS.Motion.crossfade : .spring(response: 0.4, dampingFraction: 0.9), value: shownID(offered))
    }

    private func shownID(_ offered: String?) -> String? {
        download.running.map { "running " + $0.id } ?? download.arrivedID.map { "arrived " + $0 } ?? offered
    }

    private func offer(_ id: String) -> some View {
        ModelCard {
            Text("A model that makes fewer mistakes")
                .modelCardTitle()
            Text("\(AppModel.modelLabel(id)) downloads \(AppFormat.byteSize(ModelCatalog.variant(id: id)?.sizeBytes ?? 0)) once. Until it's here, Apple Speech does the writing.")
                .modelCardLine()
            HStack(spacing: DS.Spacing.small) {
                Spacer()
                Button("Not Now") { download.declineOffer() }
                    .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                    .axLeaf("ModelCard.Button.NotNow")
                Button("Download") { model.downloadModel(id, replacing: model.settings.selectedModel) }
                    .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
                    .axLeaf("ModelCard.Button.Download")
            }
            .padding(.top, DS.Spacing.tight)
        }
    }

    private func arrival(_ id: String) -> some View {
        ModelCard {
            Text("\(AppModel.modelLabel(id)) is ready.")
                .modelCardTitle()
            if model.settings.selectedModel == id {
                Text("Parola uses it from now on.")
                    .modelCardLine()
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(Self.arrivalSeconds))
            if !Task.isCancelled { download.forgetArrival() }
        }
    }
}

private struct RunningDownload: View {
    let running: ModelDownload.Running
    let writer: String
    let cancel: () -> Void

    @State private var eta = ETACalculator()

    var body: some View {
        ModelCard {
            Text("Downloading \(AppModel.modelLabel(running.id))")
                .modelCardTitle()
            DSProgressBar(value: running.fraction)
            HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
                Text(verbatim: AppFormat.percent(running.fraction))
                    .monospacedDigit()
                if let seconds = eta.remainingSeconds(), seconds > 1 {
                    Text("\(ETACalculator.format(seconds)) left")
                        .monospacedDigit()
                }
                Spacer()
                Button("Cancel", action: cancel)
                    .buttonStyle(.quiet)
                    .foregroundStyle(DS.Color.accentInk)
                    .axLeaf("ModelCard.Button.Cancel")
            }
            .modelCardLine()
            if running.replaces != nil {
                Text("\(AppModel.modelLabel(writer)) does the writing until it's here.")
                    .modelCardLine()
            }
        }
        .onChange(of: running.fraction, initial: true) { _, fraction in eta.observe(progress: fraction) }
    }
}

private struct ModelCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) { content }
            .padding(DS.Spacing.medium)
            .frame(width: ModelDownloadCard.width, alignment: .leading)
            .raisedCard()
            .transition(.opacity)
            .axBranch("ModelCard")
    }
}

private extension View {
    func modelCardTitle() -> some View {
        font(DS.Font.bodyStrong).foregroundStyle(DS.Color.primaryText).fixedSize(horizontal: false, vertical: true)
    }

    func modelCardLine() -> some View {
        font(DS.Font.secondary).foregroundStyle(DS.Color.secondaryText).fixedSize(horizontal: false, vertical: true)
    }
}
