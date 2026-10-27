import Foundation

/// The model ids an OpenAI-compatible server lists at `GET <base>/models`, for the editor's Model menu.
public enum OpenAICompatibleCatalog {
    private static let listingSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 8
        return URLSession(configuration: config)
    }()

    public static func models(
        baseURL: URL,
        apiKey: String?,
        session: URLSession? = nil
    ) async throws -> [String] {
        var request = URLRequest(url: baseURL.appending(path: "models"))
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await (session ?? listingSession).data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CloudLLMError.malformedResponse(provider: .custom)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CloudLLMError.requestFailed(provider: .custom, status: http.statusCode, body: "")
        }
        struct Listing: Decodable {
            struct Model: Decodable { let id: String }
            let data: [Model]
        }
        guard let listing = try? JSONDecoder().decode(Listing.self, from: data) else {
            throw CloudLLMError.malformedResponse(provider: .custom)
        }
        // Gemini lists ids as models/<id>, and chat wants the bare id.
        let ids = listing.data.map { $0.id.hasPrefix("models/") ? String($0.id.dropFirst("models/".count)) : $0.id }
        return Array(Set(ids)).sorted()
    }
}
