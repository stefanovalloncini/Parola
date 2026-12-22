import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Model download beside the app")
struct ModelDownloadTests {
    private static let apple = "apple-speech-analyzer"
    private static let better = "openai_whisper-large-v3_turbo"

    private func makeModel() -> AppModel {
        AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("model-download"))
    }

    @Test("a download leaves Home up and the model in use where it is")
    func runsBesideHome() async {
        let model = makeModel()
        model.settings.selectedModel = Self.apple
        let gate = AsyncStream<Void>.makeStream()
        model.modelDownloadOperation = { _, progress in
            progress(0.4)
            for await _ in gate.stream { break }
        }
        #expect(model.downloadModel(Self.better, replacing: Self.apple))
        await waitUntil { model.modelDownload.running?.fraction == 0.4 }
        #expect(model.isBrowsingLibrary)
        #expect(model.settings.selectedModel == Self.apple)

        gate.continuation.yield()
        await waitUntil { model.modelDownload.arrivedID == Self.better }
        #expect(model.modelDownload.running == nil)
        #expect(model.isBrowsingLibrary)
    }

    @Test("the new model takes over when it lands, unless another was picked meanwhile")
    func takesOverOnArrival() {
        let download = ModelDownload(defaults: temporaryDefaults(), offeredID: Self.better)
        download.began(Self.better, replacing: Self.apple)
        #expect(download.arrived(Self.better, selected: Self.apple) == Self.better)
        download.began(Self.better, replacing: Self.apple)
        #expect(download.arrived(Self.better, selected: "openai_whisper-tiny") == nil)
        #expect(download.arrivedID == Self.better)
    }

    @Test("a failed or cancelled download changes nothing")
    func stoppedDownloadKeepsTheModel() async {
        let model = makeModel()
        model.settings.selectedModel = Self.apple
        model.modelDownloadOperation = { _, _ in throw URLError(.notConnectedToInternet) }
        #expect(model.downloadModel(Self.better, replacing: Self.apple))
        await waitUntil { model.modelActionError != nil }
        #expect(model.modelDownload.running == nil)
        #expect(model.settings.selectedModel == Self.apple)

        model.modelDownloadOperation = { _, _ in try await Task.sleep(for: .seconds(60)) }
        #expect(model.downloadModel(Self.better, replacing: Self.apple))
        model.cancelModelDownload()
        #expect(model.modelDownload.running == nil)
        #expect(model.settings.selectedModel == Self.apple)
    }

    @Test("the better model is suggested to Apple Speech alone, until it is declined")
    func offerRules() {
        let defaults = temporaryDefaults()
        let download = ModelDownload(defaults: defaults, offeredID: Self.better)
        #expect(download.offer(selected: Self.apple, downloaded: []) == Self.better)
        #expect(download.offer(selected: "openai_whisper-tiny", downloaded: []) == nil)
        #expect(download.offer(selected: Self.apple, downloaded: ["openai_whisper-tiny"]) == nil)

        download.began(Self.better, replacing: Self.apple)
        #expect(download.offer(selected: Self.apple, downloaded: []) == nil)
        download.stopped()
        download.declineOffer()
        #expect(download.offer(selected: Self.apple, downloaded: []) == nil)
        #expect(ModelDownload(defaults: defaults, offeredID: Self.better).offer(selected: Self.apple, downloaded: []) == nil)
    }

    @Test("nothing is suggested where downloads are barred")
    func managedMacGetsNoOffer() {
        #expect(ModelDownload.offer(managed: ManagedConfiguration(plistOverride: [:])) == Self.better)
        #expect(ModelDownload.offer(managed: ManagedConfiguration(plistOverride: ["disableModelDownloads": true])) == nil)
    }
}
