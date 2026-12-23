import Foundation
import SwiftUI
import ParolaCore

extension AppModel {
    func refreshModelList(listing: @escaping @Sendable () -> [ModelInfo] = { ModelStore.shared.listedCatalog() }) {
        modelListTask?.cancel()
        modelListTask = Task { [weak self] in
            let listed = await Task.detached(priority: .utility, operation: listing).value
            guard !Task.isCancelled else { return }
            self?.installModelList(listed)
        }
    }

    private func installModelList(_ listed: [ModelInfo]) {
        availableModels = listed
        if !availableModels.contains(where: { $0.name == settings.modelName }) {
            settings.modelName = UserSettings.defaultModelID()
        }
        refreshModelStorage(for: listed.filter(\.isInstalled).map(\.name))
    }

    private func refreshModelStorage(for installed: [String]) {
        storageTask?.cancel()
        storageTask = Task { [weak self] in
            let (sizes, free) = await Task.detached(priority: .utility) { () -> ([String: Int], Int64?) in
                var sizes: [String: Int] = [:]
                for name in installed where ModelCatalog.variant(id: name)?.engineID != .appleSpeech {
                    if let bytes = ModelStore.shared.sizeOnDisk(name) { sizes[name] = bytes }
                }
                return (sizes, ModelStore.shared.diskSpace()?.freeBytes)
            }.value
            guard !Task.isCancelled else { return }
            self?.modelDiskBytes = sizes
            self?.freeDiskBytes = free
        }
    }

    /// Models can be downloaded again, so iCloud Backup leaves their folder out.
    func keepModelsOutOfBackup() {
        var folder = ModelStore.shared.directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    func downloadModel(_ name: String) {
        guard modelDownloadTasks[name] == nil, !ModelStore.shared.isInstalled(name) else { return }
        modelDownloads[name] = 0
        modelDownloadTasks[name] = Task { [weak self] in
            guard let self else { return }
            guard await downloadGate.allowsDownload(of: name) else {
                modelDownloads[name] = nil
                modelDownloadTasks[name] = nil
                return
            }
            do {
                _ = try await ScreenAwake.during {
                    try await ModelStore.shared.download(variant: name, progress: { fraction in
                        Task { @MainActor in self.modelDownloads[name] = fraction }
                    })
                }
            } catch {
                if Task.isCancelled {
                    // A task of its own: this one is cancelled, and the store would turn it away.
                    await Task { try? await ModelStore.shared.discardUnfinishedDownload(variant: name) }.value
                } else {
                    self.lastError = FailureText.message(for: error)
                }
            }
            self.modelDownloads[name] = nil
            self.modelDownloadTasks[name] = nil
            self.refreshModelList()
        }
    }

    func cancelModelDownload(_ name: String) {
        modelDownloadTasks[name]?.cancel()
    }

    @discardableResult
    func deleteModel(_ name: String, in store: ModelStore = .shared) -> Task<Void, Never>? {
        guard modelsBeingDeleted.insert(name).inserted else { return nil }
        return Task { [weak self] in
            await self?.coordinator.modelResidency.free(name)
            try? store.deleteLeftovers(variant: name)
            try? store.delete(variant: name)
            self?.modelsBeingDeleted.remove(name)
            self?.refreshModelList()
        }
    }
}
