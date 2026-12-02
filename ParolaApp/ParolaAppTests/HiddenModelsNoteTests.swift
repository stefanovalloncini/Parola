import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Models hidden for memory")
struct HiddenModelsNoteTests {
    private static let large = "openai_whisper-large-v3"

    private func makeModel(memory: UInt64) -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("hidden-models"))
        model.physicalMemoryBytes = memory
        return model
    }

    @Test("a Mac short of memory says some models are hidden and why, until the model is downloaded")
    func noteFollowsMemoryAndDownloads() {
        let small = makeModel(memory: 8 << 30)
        let note = small.hiddenModelsNote
        #expect(note?.contains(AppFormat.memorySize(8 << 30)) == true)

        small.availableModels = [
            ModelInfo(name: Self.large, label: "", approximateSizeBytes: nil, isMultilingual: true, isInstalled: true)
        ]
        #expect(small.hiddenModelsNote == nil)

        #expect(makeModel(memory: 32 << 30).hiddenModelsNote == nil)
    }
}
