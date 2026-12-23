import Foundation
import os

/// The models an Ollama server has pulled, so a picker can offer them instead of asking the user
/// to type a name that has to match exactly, and which of them it passes on to a server elsewhere.
public enum OllamaCatalog {
    struct Model: Decodable {
        let name: String
        let size: Int64?
        let remote_host: String?
        let remote_model: String?

        var isPassedOn: Bool { !(remote_host ?? "").isEmpty || !(remote_model ?? "").isEmpty || OllamaCatalog.isOnlineName(name) }
    }

    private static let listingSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 5
        return URLSession(configuration: config)
    }()

    /// The models a server on this Mac last said it passes on, whatever they are called there.
    private static let passedOn = OSAllocatedUnfairLock(initialState: [Int: Set<String>]())

    public static func installedModels(
        endpoint: URL,
        session: URLSession? = nil
    ) async throws -> [String] {
        try await listing(at: endpoint, session: session).map(\.name).sorted()
    }

    static func listing(at endpoint: URL, session: URLSession? = nil) async throws -> [Model] {
        let (data, response) = try await (session ?? listingSession)
            .data(from: endpoint.appending(path: "api/tags"), delegate: SameHostRedirects())
        guard let http = response as? HTTPURLResponse else {
            throw OllamaError.malformedResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw OllamaError.requestFailed(status: http.statusCode, body: "")
        }
        struct Listing: Decodable { let models: [Model] }
        guard let models = try? JSONDecoder().decode(Listing.self, from: data).models else {
            throw OllamaError.malformedResponse
        }
        if LanguageModelProviderChoice.isLoopback(endpoint) {
            passedOn.withLock { $0[port(of: endpoint)] = Set(models.filter(\.isPassedOn).map { key($0.name) }) }
        }
        return models
    }

    /// Whether the server on this Mac at `endpoint` passes `model` on: by its name, or because the server said so.
    static func isPassedOn(_ model: String, at endpoint: URL) -> Bool {
        isOnlineName(model) || passedOn.withLock { $0[port(of: endpoint)]?.contains(key(model)) ?? false }
    }

    /// Asks the server on this Mac about `model` before it is given any text, and throws unless the model runs there.
    static func confirmRunsHere(_ model: String, at endpoint: URL, session: URLSession? = nil) async throws {
        let models: [Model]
        do {
            models = try await listing(at: endpoint, session: session)
        } catch where ServerAddress.isUnanswered(error) {
            throw OllamaError.unreachable(address: ServerAddress.of(endpoint))
        }
        guard let listed = models.first(where: { key($0.name) == key(model) }) else {
            let body = try JSONEncoder().encode(["error": "model '\(model)' not found"])
            throw OllamaError.requestFailed(status: 404, body: String(decoding: body, as: UTF8.self))
        }
        guard !listed.isPassedOn else { throw OllamaError.runsOnline(model: model) }
    }

    /// The same question about a custom endpoint on this Mac, which may be an Ollama under its other address or another server.
    static func refuseOnlineModel(_ model: String, behind baseURL: URL, session: URLSession? = nil) async throws {
        guard var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return }
        parts.path = ""
        guard let root = parts.url, let models = try? await listing(at: root, session: session) else { return }
        guard !models.contains(where: { key($0.name) == key(model) && $0.isPassedOn }) else { throw OllamaError.runsOnline(model: model) }
    }

    /// Ollama names the models it runs on its own servers `name:cloud` or `name:size-cloud`.
    private static func isOnlineName(_ model: String) -> Bool { key(model).hasSuffix("cloud") }

    private static func key(_ model: String) -> String {
        let name = model.trimmingCharacters(in: .whitespaces).lowercased()
        return (name.split(separator: "/").last ?? "").contains(":") ? name : name + ":latest"
    }

    private static func port(of endpoint: URL) -> Int { endpoint.port ?? 80 }
}
