import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

/// Gets a model on this Mac ready ahead of the request that will need it. Never contacts an online service.
public enum LanguageModelWarmUp {
    /// Has the system load Apple's model and read `instructions`; nothing happens where the model can't answer.
    public static func onDevice(instructions: String) async {
        guard await !LanguageModelFactory.onDeviceIsMocked(), LanguageModelFactory.onDeviceUnavailableReason() == nil else { return }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, visionOS 26.0, *) {
            LanguageModelSession(instructions: instructions).prewarm()
        }
        #endif
    }

    /// Asks the Ollama on this Mac to load `model`, when `fits` agrees to the size the model has there. A server elsewhere is
    /// left alone, and so is a cloud model, which the server on this Mac would pass on.
    public static func ollama(
        _ model: String, endpoint: URL, session: URLSession = .shared, fits: @Sendable (_ bytes: Int64) async -> Bool
    ) async {
        guard LanguageModelProviderChoice.isLoopback(endpoint),
              let (listing, _) = try? await session.data(from: endpoint.appending(path: "api/tags"), delegate: SameHostRedirects()),
              let models = try? JSONDecoder().decode(OllamaListing.self, from: listing).models,
              let listed = models.first(where: { $0.name == model || $0.name == model + ":latest" }),
              listed.remote_host?.isEmpty ?? true, await fits(listed.size) else { return }
        var request = URLRequest(url: endpoint.appending(path: "api/generate"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // With no prompt Ollama only loads the model; another num_ctx than the real request's would make it load twice.
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "model": model, "stream": false, "options": ["num_ctx": OllamaLanguageModel.defaultContextTokens],
        ])
        _ = try? await session.data(for: request, delegate: SameHostRedirects())
    }

    private struct OllamaListing: Decodable {
        struct Model: Decodable {
            let name: String
            let size: Int64
            let remote_host: String?
        }

        let models: [Model]
    }
}
