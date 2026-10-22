import Foundation
import ParolaCore
import ParolaTestSupport
@testable import ParolaSpeech

/// The store the dev-only builders download into. It never leaves the temporary directory, and a root the caller reuses is kept.
struct ScratchVoiceStore {
    struct OutsideTemporaryDirectory: Error, CustomStringConvertible {
        let path: String
        var description: String { "\(path) is outside the temporary directory, so the builders won't use it as a voice store" }
    }

    let directory: URL
    let host: SpeechEngineHost
    let store: VoiceStore
    private let removesDirectory: Bool

    init(reusing reusedRoot: URL?, prefix: String) throws {
        let directory = reusedRoot ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try Self.requireTemporary(directory.appendingPathComponent("voices", isDirectory: true))

        let defaults = temporaryDefaults("parola-\(prefix)-")
        let modelStore = ModelStore(
            modelsDirectory: directory, defaults: defaults, managedConfiguration: ManagedConfiguration(storage: defaults)
        )
        let host = SpeechEngineHost(watchesMemoryPressure: false)
        let store = VoiceStore(modelStore: modelStore, isLicenceAcknowledged: { _ in true }, evict: { await host.evict($0) })
        try Self.requireTemporary(store.root)

        self.directory = directory
        self.host = host
        self.store = store
        self.removesDirectory = reusedRoot == nil
    }

    func renderer(for pack: VoicePack) -> (any SpeechRenderer)? {
        let folder = store.root.appendingPathComponent("FluidInference", isDirectory: true)
        let store = store
        switch pack.engine {
        case .supertonic: return SupertonicRenderer(host: host, voicesFolder: folder) { store.isInstalled(pack) }
        case .pocket: return PocketRenderer(pack: pack, host: host, voicesFolder: folder) { store.isInstalled(pack) }
        case .apple, .qwen: return nil
        }
    }

    func close() {
        if removesDirectory { try? FileManager.default.removeItem(at: directory) }
    }

    /// Both paths are resolved through their deepest existing folder, so `/var/folders/…` and `/private/var/folders/…` compare equal.
    static func requireTemporary(_ url: URL) throws {
        let temporary = resolvedPath(FileManager.default.temporaryDirectory)
        let candidate = resolvedPath(url)
        guard candidate.hasPrefix(temporary + "/") else { throw OutsideTemporaryDirectory(path: candidate) }
    }

    private static func resolvedPath(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var missing: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            missing.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        let base = existing.resolvingSymlinksInPath().path
        return missing.isEmpty ? base : ([base] + missing).joined(separator: "/")
    }
}
