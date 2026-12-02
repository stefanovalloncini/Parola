import AppKit
import UniformTypeIdentifiers

/// Parola in the Share menu: hands the shared audio and video files to Parola, which takes them as Open With does, and closes.
final class ShareViewController: NSViewController {
    override func loadView() {
        view = NSView(frame: .zero)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        Task {
            let files = await SharedFiles.urls(from: providers)
            if !files.isEmpty { await SharedFiles.open(files) }
            extensionContext?.completeRequest(returningItems: nil)
        }
    }
}

@MainActor
enum SharedFiles {
    /// The app this extension ships inside, three folders up: Parola.app/Contents/PlugIns/ParolaShare.appex.
    static var containingApp: URL {
        Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    static func urls(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers {
            if let url = await fileURL(from: provider) { urls.append(url) }
        }
        return urls
    }

    static func open(_ files: [URL]) async {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try? await NSWorkspace.shared.open(files, withApplicationAt: containingApp, configuration: configuration)
    }

    /// The file itself where the sharing app hands one over; else its audio or video, copied where it outlasts this call.
    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            return await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    continuation.resume(returning: url?.isFileURL == true ? url : nil)
                }
            }
        }
        let media = UTType.audiovisualContent.identifier
        guard provider.hasItemConformingToTypeIdentifier(media) else { return nil }
        return await withCheckedContinuation { continuation in
            provider.loadInPlaceFileRepresentation(forTypeIdentifier: media) { url, inPlace, _ in
                guard let url else { return continuation.resume(returning: nil) }
                continuation.resume(returning: inPlace ? url : keptCopy(of: url))
            }
        }
    }

    /// A copy the provider made is gone once its handler returns.
    nonisolated private static func keptCopy(of url: URL) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let copy = folder.appendingPathComponent(url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: copy)
            return copy
        } catch {
            return nil
        }
    }
}
