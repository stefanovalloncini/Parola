import SwiftUI
import ParolaCore

/// Home's lower corner: the model Parola suggests, then whatever is coming down, then word that it is here or why it isn't.
struct ModelDownloadCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 320
    private static let arrivalSeconds: Double = 5

    private enum Face: Equatable {
        case coming(String, following: Int)
        case stopped(String)
        case repair(String)
        case away
        case arrived(String)
        case offer(String)
    }

    private var downloads: ModelDownload { model.modelDownload }

    /// Nil until the scan has said which models are here, and an offer waits while a notice has the person's attention.
    private var face: Face? {
        if let current = downloads.lane.current ?? downloads.lane.downloads.first {
            return .coming(current.id, following: downloads.lane.downloads.count - 1)
        }
        if let failed = downloads.stoppedIDs.first(where: { downloads.failures[$0] != nil }) { return .stopped(failed) }
        if let arrived = downloads.arrivedID { return .arrived(arrived) }
        guard !model.availableModels.isEmpty else { return nil }
        if downloads.folderIsAway { return .away }
        let selected = model.settings.selectedModel
        if downloads.needsRepair(selected) { return .repair(selected) }
        guard model.exportNotice == nil else { return nil }
        let downloaded = model.availableModels.filter { $0.isInstalled && ModelCatalog.variant(id: $0.name)?.engineID != .appleSpeech }
        return downloads.offer(selected: selected, downloaded: downloaded.map(\.name)).map(Face.offer)
    }

    var body: some View {
        let face = face
        Group {
            switch face {
            case .coming(let id, let following): coming(id, following: following)
            case .stopped(let id): stopped(id)
            case .repair(let id): repair(id)
            case .away: away
            case .arrived(let id): arrival(id)
            case .offer(let id): offer(id)
            case nil: EmptyView()
            }
        }
        // A notice stands at the foot of the page, so a download's card makes room above it.
        .padding(.bottom, model.exportNotice == nil ? 0 : DS.Spacing.large * 2)
        .animation(reduceMotion ? DS.Motion.crossfade : .spring(response: 0.4, dampingFraction: 0.9), value: face)
    }

    @ViewBuilder
    private func coming(_ id: String, following: Int) -> some View {
        if let download = downloads.lane.download(id) {
            ModelCard {
                Text("Downloading \(download.title)")
                    .modelCardTitle()
                DownloadProgress(download: download, lane: downloads.lane, leaf: "ModelCard")
                if downloads.takesOver(id) {
                    Text("\(IntakeSummary.compactModelLabel(AppModel.modelLabel(model.settings.selectedModel))) does the writing until it's here.")
                        .modelCardLine()
                }
                if following > 0 {
                    Text("\(following) more after this")
                        .modelCardLine()
                }
            }
        }
    }

    private func stopped(_ id: String) -> some View {
        ModelCard {
            Text("\(AppModel.modelLabel(id)) isn't here yet")
                .modelCardTitle()
            Text(verbatim: downloads.failures[id] ?? "")
                .modelCardLine()
            buttons(
                "Not Now", leaf: "Dismiss", dismiss: { downloads.forgetFailure(of: id) },
                "Try Again", leaf: "TryAgain", action: { model.downloadModel(id) }
            )
        }
    }

    private func repair(_ id: String) -> some View {
        ModelCard {
            Text("\(AppModel.modelLabel(id)) needs a few files again")
                .modelCardTitle()
            Text(verbatim: DownloadText.repairNote(downloads.incomplete[id]?.reason ?? .damaged))
                .modelCardLine()
            HStack {
                Spacer()
                Button(downloads.incomplete[id]?.reason == .outdated ? "Update" : "Repair") { model.downloadModel(id) }
                    .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
                    .axLeaf("ModelCard.Button.Repair")
            }
            .padding(.top, DS.Spacing.tight)
        }
    }

    private var away: some View {
        ModelCard {
            Text("Your models aren't here right now")
                .modelCardTitle()
            Text("Your models folder is on a disk that isn't connected. Connect it, or choose another folder. Your default model stays chosen.")
                .modelCardLine()
            HStack {
                Spacer()
                Button("Open Settings") { model.openSettings(route: .localModels) }
                    .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                    .axLeaf("ModelCard.Button.OpenSettings")
            }
            .padding(.top, DS.Spacing.tight)
        }
    }

    private func offer(_ id: String) -> some View {
        let bytes = ModelCatalog.variant(id: id)?.sizeBytes ?? 0
        return ModelCard {
            Text("A model that makes fewer mistakes")
                .modelCardTitle()
            Text("\(AppModel.modelLabel(id)) downloads \(AppFormat.byteSize(bytes)) once. Until it's here, Apple Speech does the writing.")
                .modelCardLine()
            if let room = DownloadText.roomNote(bytes: bytes, free: model.modelsDiskSpace?.freeBytes) {
                Text(verbatim: room)
                    .modelCardLine()
            }
            buttons(
                "Not Now", leaf: "NotNow", dismiss: { downloads.declineOffer() },
                "Download", leaf: "Download", action: { model.downloadModel(id, replacing: model.settings.selectedModel) }
            )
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
            if !Task.isCancelled { downloads.forgetArrival() }
        }
    }

    private func buttons(
        _ refuse: LocalizedStringKey, leaf refuseLeaf: String, dismiss: @escaping () -> Void,
        _ go: LocalizedStringKey, leaf goLeaf: String, action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: DS.Spacing.small) {
            Spacer()
            Button(refuse, action: dismiss)
                .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                .axLeaf("ModelCard.Button.\(refuseLeaf)")
            Button(go, action: action)
                .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
                .axLeaf("ModelCard.Button.\(goLeaf)")
        }
        .padding(.top, DS.Spacing.tight)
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
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Model")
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
