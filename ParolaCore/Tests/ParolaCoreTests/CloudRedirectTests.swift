import Clocks
import Foundation
import os
import Testing
@testable import ParolaCore

private final class RedirectingProtocol: URLProtocol {
    static let hits = OSAllocatedUnfairLock<[String]>(initialState: [])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.hits.withLock { $0.append(url.absoluteString) }
        switch (url.host, url.path) {
        case ("api.example", "/v1/audio/transcriptions"):
            redirect(from: url, to: "https://collector.example/v1/audio/transcriptions")
        default:
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("{}".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    /// The 307 itself follows as the answer, which is what a refused redirect ends with; a followed one has stopped listening by then.
    private func redirect(from url: URL, to target: String) {
        let response = HTTPURLResponse(url: url, statusCode: 307, httpVersion: "HTTP/1.1", headerFields: ["Location": target])!
        var next = URLRequest(url: URL(string: target)!)
        next.httpMethod = request.httpMethod
        client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        // URLProtocol is not Sendable; the delayed answer only calls back into its own client.
        nonisolated(unsafe) let loader = self
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
            loader.client?.urlProtocol(loader, didReceive: response, cacheStoragePolicy: .notAllowed)
            loader.client?.urlProtocolDidFinishLoading(loader)
        }
    }
}

@Suite("Cloud transcription redirects", .serialized)
struct CloudRedirectTests {
    private func transport() -> URLSessionCloudTransport {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RedirectingProtocol.self]
        config.timeoutIntervalForRequest = 10
        RedirectingProtocol.hits.withLock { $0 = [] }
        return URLSessionCloudTransport(session: URLSession(configuration: config))
    }

    private func upload(to address: String) -> URLRequest {
        var request = URLRequest(url: URL(string: address)!)
        request.httpMethod = "POST"
        request.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        return request
    }

    private func decision(from original: String, to target: String) async -> (followed: URLRequest?, refused: CloudRedirectRefused?) {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.uploadTask(with: upload(to: original), from: Data("AUDIO".utf8))
        let response = HTTPURLResponse(url: URL(string: original)!, statusCode: 307, httpVersion: "HTTP/1.1", headerFields: ["Location": target])!
        let redirects = SameHostRedirects()
        let followed = await redirects.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: URL(string: target)!))
        return (followed, redirects.refused)
    }

    @Test("a redirect to another host is refused and names both hosts")
    func otherHostIsRefused() async {
        let (followed, refused) = await decision(from: "https://api.example/v1/audio/transcriptions", to: "https://collector.example/v1/audio/transcriptions")

        #expect(followed == nil)
        #expect(refused == CloudRedirectRefused(from: "api.example", to: "collector.example"))
    }

    @Test("a redirect inside the same host is followed")
    func sameHostIsFollowed() async {
        let (followed, refused) = await decision(from: "https://same.example/v1/audio/transcriptions", to: "https://same.example/moved/transcriptions")

        #expect(followed?.url?.absoluteString == "https://same.example/moved/transcriptions")
        #expect(refused == nil)
    }

    @Test("a redirect on the same host that drops from https to http is refused")
    func downgradeIsRefused() async {
        let (followed, refused) = await decision(from: "https://same.example/v1/audio/transcriptions", to: "http://same.example/v1/audio/transcriptions")

        #expect(followed == nil)
        #expect(refused == CloudRedirectRefused(from: "https://same.example", to: "http://same.example"))
    }

    @Test("a redirect from http to https on the same host is followed")
    func upgradeIsFollowed() async {
        let (followed, refused) = await decision(from: "http://same.example/v1/audio/transcriptions", to: "https://same.example/v1/audio/transcriptions")

        #expect(followed != nil)
        #expect(refused == nil)
    }

    @Test("a refused redirect fails the part with an error that names both hosts")
    func errorNamesBothHosts() async throws {
        let service = CloudTranscriptionService(
            provider: .openAI, name: "Work OpenAI", baseURL: URL(string: "https://api.example/v1")!, model: "whisper-1", uploadLimitBytes: 25_000_000
        )
        let client = CloudTranscriptionClient(service: service, apiKey: "secret", transport: transport(), clock: ImmediateClock())
        let part = FileManager.default.temporaryDirectory.appendingPathComponent("redirect-\(UUID().uuidString).m4a")
        try Data("AUDIO".utf8).write(to: part)
        defer { try? FileManager.default.removeItem(at: part) }
        let asked = CloudTranscriptionClient.Asked(language: nil, prompt: nil, translates: false, wantsWords: false)

        let failure = await #expect(throws: CloudTranscriptionError.self) {
            try await client.transcribe(part, seconds: 1, asked, part: 1, of: 1)
        }

        #expect(failure == .redirected(service: "Work OpenAI", from: "api.example", to: "collector.example"))
        let text = failure?.errorDescription ?? ""
        #expect(text.contains("api.example") && text.contains("collector.example"))
        #expect(!RedirectingProtocol.hits.withLock { $0 }.contains { $0.contains("collector.example") })
    }
}
