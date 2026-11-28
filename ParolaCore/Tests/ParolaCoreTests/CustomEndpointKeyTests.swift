import Foundation
import Testing
@testable import ParolaCore

@Suite("Custom endpoint keys")
struct CustomEndpointKeyTests {
    private let mistral = URL(string: "https://api.mistral.ai/v1")!
    private let deepSeek = URL(string: "https://api.deepseek.com/v1")!

    @Test("each host keeps its own key")
    func keysPerHost() async throws {
        let store = InMemoryAPIKeyStore()
        try await store.set("mistral-key", for: try #require(CloudLLMProviderID.customEndpoint(baseURL: mistral)))
        try await store.set("deepseek-key", for: try #require(CloudLLMProviderID.customEndpoint(baseURL: deepSeek)))

        #expect(try await store.customEndpointKey(for: mistral) == "mistral-key")
        #expect(try await store.customEndpointKey(for: deepSeek) == "deepseek-key")
        #expect(try await store.customEndpointKey(for: URL(string: "https://openrouter.ai/api/v1")!) == nil)
    }

    @Test("a host without its own key reads the shared one an older version stored")
    func fallsBackToTheSharedKey() async throws {
        let store = InMemoryAPIKeyStore(keys: [.custom: "old-shared-key"])
        #expect(try await store.customEndpointKey(for: mistral) == "old-shared-key")

        try await store.set("mistral-key", for: try #require(CloudLLMProviderID.customEndpoint(baseURL: mistral)))
        #expect(try await store.customEndpointKey(for: mistral) == "mistral-key")
        #expect(try await store.customEndpointKey(for: deepSeek) == "old-shared-key")
    }

    @Test("the key slot is named for the host")
    func slotName() throws {
        let slot = try #require(CloudLLMProviderID.customEndpoint(baseURL: URL(string: "https://API.Mistral.ai/v1")!))
        #expect(slot.rawValue == "custom.api.mistral.ai")
    }
}
