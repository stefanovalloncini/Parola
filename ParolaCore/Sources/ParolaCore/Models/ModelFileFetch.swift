import Foundation
import FluidAudio

/// The built-in engines' downloads go through Parola's own downloader, which weighs each file by
/// its bytes: WhisperKit's Hub counts files, so one 1.2 GB weight file moved its bar a few percent,
/// and FluidAudio reports nothing inside a file.
extension ModelStore {
    func fetchFiles(
        of source: ModelDownloadSource,
        model: String,
        including include: [String]? = nil,
        urlSession: URLSession = .shared,
        progress: (@Sendable (Double) -> Void)?
    ) async throws -> URL {
        let destination = installedURL(for: source)
        do {
            try await HuggingFaceDownloader.snapshot(
                repo: source.huggingFaceRepo,
                subpath: source.subpath.isEmpty ? nil : source.subpath,
                include: include,
                destination: destination,
                urlSession: urlSession,
                progress: progress
            )
        } catch {
            if isCancellation(error) { throw CancellationError() }
            throw ModelDownloadFailure.wrapping(error, model: model)
        }
        return destination
    }

    /// FluidAudio then finds every file and has nothing left to fetch. Should the list miss one, FluidAudio fetches it itself, so a failure here is logged and left to it.
    func prefetchParakeetFiles(of variant: String, progress: (@Sendable (Double) -> Void)?) async throws {
        guard let files = Self.parakeetFiles(for: variant),
              let source = ModelCatalog.variant(id: variant)?.downloadSource else { return }
        var scaled: (@Sendable (Double) -> Void)?
        if let progress { scaled = { progress($0 * 0.98) } }
        do {
            _ = try await fetchFiles(of: source, model: variant, including: files, progress: scaled)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            ParolaLog.error(.models, "parakeet prefetch failed for \(ModelToken(variant))", [.error: .error(error)])
        }
    }

    /// The catalog's WhisperKit folder named `subpath`; nil for a name WhisperKit's own search has to resolve.
    static func whisperKitSource(named subpath: String) -> ModelDownloadSource? {
        ModelCatalog.all.first { $0.engineID == .whisperKit && $0.downloadSource.subpath == subpath }?.downloadSource
    }

    /// What FluidAudio loads for a Parakeet model, so the files are on disk before it looks.
    static func parakeetFiles(for variantID: String) -> [String]? {
        let bundles: Set<String>
        switch variantID {
        case "nvidia_parakeet-tdt-0.6b-v3": bundles = ModelNames.ASR.requiredModelsV3(precision: .int8)
        case "nvidia_parakeet-tdt-0.6b-v2": bundles = ModelNames.ASR.requiredModels
        default: return nil
        }
        return bundles.sorted().map { $0 + "/" } + [ModelNames.ASR.vocabularyFile]
    }
}
