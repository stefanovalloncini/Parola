import Testing
import Foundation
@testable import ParolaCore

@Suite("Source link", .tags(.fileSystem))
struct SourceLinkTests {
    private func key(_ text: String) -> String? { URL(string: text).flatMap(SourceLink.key(for:)) }

    @Test("every spelling of one YouTube video shares a key")
    func youTubeForms() {
        let forms = [
            "https://www.youtube.com/watch?v=abc123",
            "https://youtube.com/watch?v=abc123&t=30s&si=zzz",
            "https://m.youtube.com/watch?v=abc123",
            "https://youtu.be/abc123?si=q",
            "https://www.youtube.com/shorts/abc123",
            "HTTP://WWW.YOUTUBE.COM/watch?v=abc123",
        ]
        #expect(Set(forms.map(key)).count == 1)
        #expect(key("https://youtu.be/other") != key(forms[0]))
    }

    @Test("other sites compare on host, path and meaningful query")
    func otherSites() {
        #expect(key("https://Vimeo.com/123/") == key("http://www.vimeo.com/123?utm_source=x"))
        #expect(key("https://vimeo.com/123") != key("https://vimeo.com/124"))
        #expect(key("https://example.com/a?x=1&y=2") == key("https://example.com/a?y=2&x=1"))
        #expect(key("file:///tmp/a.wav") == nil)
        #expect(key("https://www.facebook.com/watch/?v=1") != key("https://www.facebook.com/watch/?v=2"))
        #expect(key("https://www.youtube.com/playlist?list=A") != key("https://www.youtube.com/playlist?list=B"))
        #expect(key("https://app.example.com/#/video/1") != key("https://app.example.com/#/video/2"))
        #expect(key("https://example.com/a?si=1") != key("https://example.com/a?si=2"), "si is tracking only on YouTube")
        #expect(key("https://example.com/a#top") == key("https://example.com/a"))
    }

    private func entry(_ link: String?, at seconds: TimeInterval, deleted: Bool = false) -> LibraryEntry {
        let manifest = ParolaDocument.Manifest(
            createdAt: Date(timeIntervalSince1970: seconds), originalAudioName: "a", modelName: "m", language: "en",
            deletedAt: deleted ? Date() : nil, sourceLink: link
        )
        return LibraryEntry(id: "e\(Int(seconds))", bundleURL: URL(fileURLWithPath: "/tmp/e\(Int(seconds))"), manifest: manifest)
    }

    @Test("matches come newest first and skip entries with no link or in the trash")
    func lookup() throws {
        let entries = [
            entry("https://youtu.be/abc123", at: 100),
            entry(nil, at: 200),
            entry("https://www.youtube.com/watch?v=abc123", at: 300),
            entry("https://youtu.be/abc123", at: 400, deleted: true),
            entry("https://youtu.be/zzz", at: 500),
        ]
        let found = SourceLink.entries(matching: try #require(URL(string: "https://youtube.com/shorts/abc123")), in: entries)
        #expect(found.map(\.id) == ["e300", "e100"])
    }

    private func makeLibrary() throws -> LibraryStore {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-link-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return LibraryStore(libraryURL: url, extraIndexer: nil)
    }

    private func libraryURL(of entry: LibraryEntry) -> URL { entry.bundleURL.deletingLastPathComponent() }

    private func transcript(from source: URL?) -> Transcript {
        Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "hello world")],
            language: "en", modelName: "tiny", sourceURL: source
        )
    }

    @Test("a link transcription writes the link; a file one does not")
    func addWritesLink() async throws {
        let store = try makeLibrary()
        let web = try await store.add(transcript: transcript(from: URL(string: "https://youtu.be/abc")), audioSource: nil)
        let file = try await store.add(transcript: transcript(from: URL(fileURLWithPath: "/tmp/a.wav")), audioSource: nil)
        #expect(web.sourceLink == "https://youtu.be/abc")
        #expect(file.sourceLink == nil)
    }

    @Test("an older entry learns its link when the index reads it, and an unlinked one stays unlinked")
    func indexBackfill() async throws {
        let store = try makeLibrary()
        let old = try await store.add(transcript: transcript(from: URL(string: "https://youtu.be/abc")), audioSource: nil)
        let plain = try await store.add(transcript: transcript(from: nil), audioSource: nil)
        try ParolaDocument.updateManifest(at: old.bundleURL) { $0.sourceLink = nil }
        await store.flush()
        try? FileManager.default.removeItem(at: libraryURL(of: old).appendingPathComponent(".search-index", isDirectory: true))
        let reopened = LibraryStore(libraryURL: libraryURL(of: old), extraIndexer: nil)
        #expect(await reopened.list().first { $0.id == old.id }?.sourceLink == nil)

        _ = await reopened.search("hello")

        let after = await reopened.list()
        #expect(after.first { $0.id == old.id }?.sourceLink == "https://youtu.be/abc")
        #expect(after.first { $0.id == plain.id }?.sourceLink == nil)
    }

    @Test("opening an entry stamps its link once")
    func loadBackfill() async throws {
        let store = try makeLibrary()
        let old = try await store.add(transcript: transcript(from: URL(string: "https://vimeo.com/9")), audioSource: nil)
        try ParolaDocument.updateManifest(at: old.bundleURL) { $0.sourceLink = nil }
        await store.dropCaches()
        let loaded = try await store.load(old.id)
        #expect(loaded.entry.sourceLink == "https://vimeo.com/9")
    }

    @Test("the one-time backfill stamps a web entry from its transcript, leaves a file entry alone, and runs once")
    func oneTimeBackfill() async throws {
        let store = try makeLibrary()
        let web = try await store.add(transcript: transcript(from: URL(string: "https://youtu.be/abc")), audioSource: nil, source: .web)
        let file = try await store.add(transcript: transcript(from: URL(string: "https://youtu.be/def")), audioSource: nil, source: .file)
        for entry in [web, file] { try ParolaDocument.updateManifest(at: entry.bundleURL) { $0.sourceLink = nil } }
        await store.flush()
        let folder = libraryURL(of: web)
        removexattr(folder.path, "app.parola.link-backfill-done", 0)

        let first = LibraryStore(libraryURL: folder, extraIndexer: nil)
        await first.warmSearchIndex()
        await first.waitForSourceLinkBackfill()
        let stamped = await first.list()
        #expect(stamped.first { $0.id == web.id }?.sourceLink == "https://youtu.be/abc")
        #expect(stamped.first { $0.id == file.id }?.sourceLink == nil)

        try ParolaDocument.updateManifest(at: web.bundleURL) { $0.sourceLink = nil }
        let second = LibraryStore(libraryURL: folder, extraIndexer: nil)
        await second.warmSearchIndex()
        await second.waitForSourceLinkBackfill()
        #expect(await second.list().first { $0.id == web.id }?.sourceLink == nil, "it ran once")
    }
}
