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
            if let pin = source.pin {
                try await HuggingFaceDownloader.snapshot(
                    repo: source.huggingFaceRepo,
                    revision: pin.revision,
                    include: pin.include,
                    to: destination,
                    urlSession: urlSession,
                    progress: progress
                )
            } else {
                try await HuggingFaceDownloader.snapshot(
                    repo: source.huggingFaceRepo,
                    subpath: source.subpath.isEmpty ? nil : source.subpath,
                    include: include,
                    destination: destination,
                    urlSession: urlSession,
                    progress: progress
                )
            }
        } catch {
            if isCancellation(error) { throw CancellationError() }
            throw ModelDownloadFailure.wrapping(error, model: model)
        }
        return destination
    }

    /// WhisperKit fetches a missing tokenizer by itself as the model loads, unseen, and can't on a device that is offline by then.
    /// It still can when this fails, so the model that has just landed isn't lost over it.
    func fetchTokenizer(forWhisperAt folder: URL, urlSession: URLSession = .shared) async {
        guard !AddedModelCheck.missingTokenizerFiles(in: folder, tokenizerCache: tokenizerCacheDirectory).isEmpty,
              let repo = AddedModelCheck.tokenizerRepo(forModelAt: folder) else { return }
        do {
            try await HuggingFaceDownloader.snapshot(
                repo: repo, subpath: nil, include: AddedModelCheck.tokenizerFiles,
                destination: tokenizerCacheDirectory.appendingPathComponent(repo, isDirectory: true), urlSession: urlSession, progress: nil
            )
        } catch {
            ParolaLog.notice(.models, "a Whisper tokenizer didn't come with its model", [.error: .error(error)])
        }
    }

    /// FluidAudio then finds every file. It never downloads one itself, so a failure here fails the download.
    func prefetchParakeetFiles(of variant: String, progress: (@Sendable (Double) -> Void)?) async throws {
        guard let source = ModelCatalog.variant(id: variant)?.downloadSource,
              let files = source.pin?.include ?? Self.parakeetFiles(for: variant) else { return }
        var scaled: (@Sendable (Double) -> Void)?
        if let progress { scaled = { progress($0 * 0.98) } }
        do {
            _ = try await fetchFiles(of: source, model: variant, including: files, progress: scaled)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            ParolaLog.error(.models, "parakeet prefetch failed for \(ModelToken(variant))", [.error: .error(error)])
            throw error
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
        case ModelCatalog.parakeetV3ID: bundles = ModelNames.ASR.requiredModelsV3(precision: .int8)
        case ModelCatalog.parakeetV2ID: bundles = ModelNames.ASR.requiredModels
        default: return nil
        }
        return bundles.sorted().map { $0 + "/" } + [ModelNames.ASR.vocabularyFile]
    }
}
