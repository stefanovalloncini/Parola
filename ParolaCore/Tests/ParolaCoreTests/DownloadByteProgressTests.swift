import Foundation
import os
import Testing
@testable import ParolaCore

@Suite("Download progress")
struct DownloadByteProgressTests {
    @Test("progress follows the bytes inside a file and across files, and only the named files come down")
    func followsTheBytes() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-bytes-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let hub = ChunkedHub(files: [
            ("config.json", Data(repeating: 1, count: 1_000)),
            ("Encoder.mlmodelc/weights/weight.bin", Data(repeating: 2, count: 400_000)),
            ("EncoderInt4.mlmodelc/weights/weight.bin", Data(repeating: 3, count: 200_000)),
        ])
        let reports = OSAllocatedUnfairLock(initialState: [Double]())

        try await HuggingFaceDownloader.snapshot(
            repo: "test/repo",
            subpath: nil,
            include: ["Encoder.mlmodelc/", "config.json"],
            destination: dir,
            urlSession: hub.session,
            progress: { fraction in
                reports.withLock { $0.append(fraction) }
                hub.noteReport()
            }
        )

        let values = reports.withLock { $0 }
        #expect(values.filter { $0 > 0.05 && $0 < 0.95 }.count >= 5, "\(values)")
        #expect(values == values.sorted())
        #expect(values.last == 1)
        let weights = try Data(contentsOf: dir.appendingPathComponent("Encoder.mlmodelc/weights/weight.bin"))
        #expect(weights.count == 400_000)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("EncoderInt4.mlmodelc").path))
        #expect(Set(hub.fetched) == ["config.json", "Encoder.mlmodelc/weights/weight.bin"])
    }
}

/// Serves a repo listing and its files, each body in pieces, the next one only once a progress report has come in:
/// URLSession folds pieces that arrive together into one write.
private final class ChunkedHub: Sendable {
    static let header = "X-Chunked-Hub"
    private static let hubs = OSAllocatedUnfairLock(initialState: [String: ChunkedHub]())

    let files: [(path: String, body: Data)]
    let session: URLSession
    private let seen = OSAllocatedUnfairLock(initialState: [String]())
    private let reports = OSAllocatedUnfairLock(initialState: 0)

    func noteReport() { reports.withLock { $0 += 1 } }

    /// Gives up after a few seconds, so a downloader that never reports still finishes and fails the test.
    func awaitReport(after count: Int) {
        let deadline = Date().addingTimeInterval(120)
        while reports.withLock({ $0 }) <= count, Date() < deadline { usleep(1_000) }
    }

    var reportCount: Int { reports.withLock { $0 } }

    init(files: [(String, Data)]) {
        self.files = files.map { (path: $0.0, body: $0.1) }
        let id = UUID().uuidString
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChunkedHubProtocol.self]
        configuration.httpAdditionalHeaders = [Self.header: id]
        session = URLSession(configuration: configuration)
        Self.hubs.withLock { $0[id] = self }
    }

    var fetched: [String] { seen.withLock { $0 } }

    static func hub(for request: URLRequest) -> ChunkedHub? {
        guard let id = request.value(forHTTPHeaderField: header) else { return nil }
        return hubs.withLock { $0[id] }
    }

    func isListing(_ url: URL) -> Bool { url.path.hasPrefix("/api/models/") }

    func reply(to url: URL) -> Data? {
        if isListing(url) {
            let entries = files.map { ["type": "file", "path": $0.path, "size": $0.body.count] as [String: Any] }
            return try? JSONSerialization.data(withJSONObject: entries)
        }
        guard let range = url.path.range(of: "/resolve/main/") else { return nil }
        let path = String(url.path[range.upperBound...])
        seen.withLock { $0.append(path) }
        return files.first { $0.path == path }?.body
    }
}

private final class ChunkedHubProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { ChunkedHub.hub(for: request) != nil }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let hub = ChunkedHub.hub(for: request), let body = hub.reply(to: url),
              let client else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Length": "\(body.count)"]
        )!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        guard !hub.isListing(url) else {
            client.urlProtocol(self, didLoad: body)
            client.urlProtocolDidFinishLoading(self)
            return
        }
        let feed = Feed(source: self, client: client)
        DispatchQueue.global().async {
            var offset = 0
            while offset < body.count {
                let end = min(offset + 40_000, body.count)
                let before = hub.reportCount
                feed.client.urlProtocol(feed.source, didLoad: body.subdata(in: offset..<end))
                if end < body.count { hub.awaitReport(after: before) }
                offset = end
            }
            feed.client.urlProtocolDidFinishLoading(feed.source)
        }
    }

    override func stopLoading() {}

    // @unchecked is safe: only the one queue the body is fed from touches the client after startLoading returns.
    private struct Feed: @unchecked Sendable {
        let source: URLProtocol
        let client: any URLProtocolClient
    }
}
