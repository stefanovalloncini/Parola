import Foundation
import Testing
import os
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// Hands each link a copy of the fixture in a folder of its own, under the link as its title, except the ones told to fail.
private final class ListLinkFetcher: LinkFetcher {
    let fixture: URL
    let failing: Set<String>
    let reason: LinkDownloadFailure.Reason
    private let state = OSAllocatedUnfairLock<(asked: [String], folders: [URL])>(initialState: ([], []))

    init(fixture: URL, failing: Set<String> = [], reason: LinkDownloadFailure.Reason = .unavailable(.removed)) {
        self.fixture = fixture
        self.failing = failing
        self.reason = reason
    }

    var asked: [String] { state.withLock { $0.asked } }
    var folders: [URL] { state.withLock { $0.folders } }

    func fetchAudio(url: URL, progress: @escaping @Sendable (LinkFetchEvent) -> Void) async throws -> FetchedMedia {
        state.withLock { $0.asked.append(url.absoluteString) }
        progress(.downloading(fraction: 0.5))
        if failing.contains(url.absoluteString) {
            throw ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: reason, site: "YouTube"))
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-yt-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("audio.wav")
        try FileManager.default.copyItem(at: fixture, to: file)
        state.withLock { $0.folders.append(folder) }
        return FetchedMedia(
            fileURL: file, metadata: LinkMetadata(title: "Talk \(url.lastPathComponent)", webpageURL: url), workingDirectory: folder
        )
    }

    func fetchCaptions(url: URL, language: String?) async throws -> FetchedCaptions {
        throw ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: .noCaptions))
    }

    func listPlaylist(url: URL) async throws -> LinkPlaylist {
        LinkPlaylist(title: "Talks", videos: ["a1", "b2", "c3"].map { LinkPlaylist.Video(url: URL(string: "https://youtu.be/\($0)")!) })
    }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Links in the Queue", .serialized, .timeLimit(.minutes(1)))
    struct LinkQueueTests {
        private static let links = ["https://youtu.be/a1", "https://youtu.be/b2", "https://youtu.be/c3"]

        private func makeModel(_ fetcher: ListLinkFetcher, library: URL = makeTempLibraryURL("link-queue")) -> AppModel {
            AppModel(bootstrap: AppBootstrap(
                mode: .test, library: library, defaultsOverride: temporaryDefaults(), sideEffects: [],
                filePicker: TestFilePicker(), clock: ContinuousClock(), linkFetcher: fetcher
            ))
        }

        private func videos(_ links: [String] = links) throws -> [LinkPlaylist.Video] {
            try links.map { LinkPlaylist.Video(url: try #require(URL(string: $0))) }
        }

        @Test("a link that fails leaves its row failed, and the ones behind it still land, in order")
        func oneFailureGoesOn() async throws {
            let fixture = try makeLinkFixtureWAV()
            defer { try? FileManager.default.removeItem(at: fixture) }
            try await withMocksCleared([.transcriber]) {
                await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(
                    segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "words")]
                ))
                let fetcher = ListLinkFetcher(fixture: fixture, failing: [Self.links[1]])
                let model = makeModel(fetcher)

                model.linkQueue.add(try videos(), into: nil)
                await waitUntil { model.batchTask == nil && model.batchJobs.allSatisfy { $0.status == .failed || $0.entryID != nil } }

                #expect(fetcher.asked == Self.links)
                #expect(model.batchJobs.map(\.status) == [.done, .failed, .done])
                await waitUntil { model.libraryEntries.count == 2 }
                #expect(Set(model.libraryEntries.map(\.title)) == ["Talk a1", "Talk c3"])
                let sources = Set(model.libraryEntries.map(\.manifest.source))
                #expect(sources == [.web])
                #expect(Set(model.libraryEntries.compactMap(\.sourceLink)) == [Self.links[0], Self.links[2]])
                await waitUntil { fetcher.folders.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) } }
            }
        }

        @Test("a failure the next links would meet too holds the Queue with every link in it, and says why")
        func sharedFailureHoldsTheQueue() async throws {
            let fetcher = ListLinkFetcher(fixture: URL(fileURLWithPath: "/tmp/never.wav"), failing: Set(Self.links), reason: .botCheck)
            let model = makeModel(fetcher)

            model.linkQueue.add(try videos(), into: nil)
            await waitUntil { model.canResumeBatch && !fetcher.asked.isEmpty }

            // The next link may have begun when the failure arrives; none after it does.
            #expect(fetcher.asked.first == Self.links[0])
            #expect(!fetcher.asked.contains(Self.links[2]))
            #expect(model.batchJobs.map(\.status) == [.pending, .pending, .pending])
            #expect(model.exportNotice?.tone == .failure)
        }

        @Test("only a failure of this Mac or a bot check holds the Queue", arguments: [
            (LinkDownloadFailure.Reason.diskFull, true), (.toolMissing, true), (.toolFailedToStart, true), (.botCheck, true),
            (.unreachable, false), (.unavailable(.removed), false), (.refused(httpStatus: 403), false),
        ])
        func holdingFailures(reason: LinkDownloadFailure.Reason, holds: Bool) {
            #expect(LinkQueue.stopsQueue(ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: reason))) == holds)
        }

        @Test("links left in the Queue come back to it after a quit, waiting for Resume")
        func surviveRelaunch() throws {
            let library = makeTempLibraryURL("link-queue-relaunch")
            let fetcher = ListLinkFetcher(fixture: URL(fileURLWithPath: "/tmp/never.wav"))
            let model = makeModel(fetcher, library: library)
            model.pauseBatchQueue()
            model.linkQueue.add(try videos(), into: nil)

            let restored = makeModel(fetcher, library: library)

            #expect(restored.batchJobs.map(\.url.absoluteString) == Self.links)
            #expect(restored.deferredLinks.isEmpty)
            #expect(restored.canResumeBatch)
            #expect(fetcher.asked.isEmpty)
        }

        @Test("several links dropped on a folder wait in the Queue for it, without the one already there")
        func droppedLinksKeepTheirFolder() async throws {
            let model = makeModel(ListLinkFetcher(fixture: URL(fileURLWithPath: "/tmp/never.wav")))
            let folder = try await model.folderStore.create(named: "Clients").id
            await model.reloadFolders()
            model.pauseBatchQueue()
            model.linkQueue.add(try videos([Self.links[1]]), into: nil)

            await model.drop(try videos().map(\.url), on: .now, into: folder).value

            #expect(model.batchJobs.map(\.url.absoluteString) == [Self.links[1], Self.links[0], Self.links[2]])
            #expect(model.batchJobs.map(\.folderID) == [nil, folder, folder])
            #expect(model.deferredLinks.isEmpty)
        }

        @Test("links the Queue already holds are left out unless they are to run again, and a playlist brings its videos")
        func draftLeavesOutKnownLinks() async throws {
            let fetcher = ListLinkFetcher(fixture: URL(fileURLWithPath: "/tmp/never.wav"))
            let model = makeModel(fetcher)
            model.pauseBatchQueue()
            model.linkQueue.add(try videos([Self.links[1]]), into: nil)
            let draft = LinkDraft()
            draft.open(with: [], fetcher: fetcher, knownPages: model.linkQueue.knownPages(), policy: .alwaysAsk)
            defer { draft.close() }

            draft.text = "https://youtu.be/a1 https://www.youtube.com/watch?v=b2"
            #expect(draft.known.count == 1)
            #expect(draft.chosen.map(\.url.absoluteString) == ["https://youtu.be/a1"])
            draft.repeatsKnown = true
            #expect(draft.chosen.count == 2)

            draft.text = "https://www.youtube.com/playlist?list=PL1"
            #expect(draft.chosen.isEmpty, "nothing to run until the playlist is listed")
            await draft.reading?.value
            #expect(draft.chosen.map(\.url.absoluteString) == Self.links)
            draft.takesWholePlaylist = false
            #expect(draft.chosen.map(\.url.absoluteString) == [Self.links[0]])
        }
    }
}
