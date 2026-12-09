import Foundation
import Testing
@testable import ParolaCore

/// Stand-in bundles with the metadata the family detection reads, and the tokenizer files when asked; nothing in it loads.
private struct FakeWhisperFolder {
    var vocabulary = 51865
    var width = 384
    var tokenizer = true
    var tokenizerConfig = true

    @discardableResult
    func write(to folder: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let outputs = [
            "MelSpectrogram": #"{"name": "melspectrogram_features", "shape": "[1, 80, 1, 3000]"}"#,
            "AudioEncoder": #"{"name": "encoder_output_embeds", "shape": "[1, \#(width), 1, 1500]"}"#,
            "TextDecoder": #"{"name": "logits", "shape": "[1, 1, \#(vocabulary)]"}"#,
        ]
        for (name, output) in outputs {
            let bundle = folder.appendingPathComponent("\(name).mlmodelc", isDirectory: true)
            try fm.createDirectory(at: bundle.appendingPathComponent("weights"), withIntermediateDirectories: true)
            try Data("compiled".utf8).write(to: bundle.appendingPathComponent("coremldata.bin"))
            try Data("weights".utf8).write(to: bundle.appendingPathComponent("weights/weight.bin"))
            try Data(#"[{"outputSchema": [\#(output)]}]"#.utf8).write(to: bundle.appendingPathComponent("metadata.json"))
        }
        if tokenizer { try Data("{}".utf8).write(to: folder.appendingPathComponent("tokenizer.json")) }
        if tokenizerConfig { try Data("{}".utf8).write(to: folder.appendingPathComponent("tokenizer_config.json")) }
        return folder
    }
}

private final class TrashProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var moved: [URL] = []
    let trash: URL

    init(_ trash: URL) { self.trash = trash }

    func move(_ url: URL) throws {
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
        lock.withLock { moved.append(url) }
    }

    var items: [URL] { lock.withLock { moved } }
}

@Suite("Added models")
struct AddedModelTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("parola-added-\(UUID().uuidString)")

    private func cleanUp() { try? FileManager.default.removeItem(at: root) }

    private func store(trash: TrashProbe? = nil) -> ModelStore {
        let probe = trash ?? TrashProbe(root.appendingPathComponent("Trash"))
        return ModelStore(
            modelsDirectory: root.appendingPathComponent("Models"),
            managedConfiguration: ManagedConfiguration(plistOverride: [:]),
            moveToTrash: { try probe.move($0) }
        )
    }

    private func source(_ name: String = "my-whisper", _ folder: FakeWhisperFolder = FakeWhisperFolder()) throws -> URL {
        try folder.write(to: root.appendingPathComponent("Source/\(name)"))
    }

    private func cacheTokenizer(_ repo: String, in store: ModelStore) throws {
        let folder = store.tokenizerCacheDirectory.appendingPathComponent(repo, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"cached": true}"#.utf8).write(to: folder.appendingPathComponent("tokenizer.json"))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("tokenizer_config.json"))
    }

    // MARK: - The check

    @Test("a folder with the three compiled bundles and its own tokenizer passes")
    func completeFolderPasses() throws {
        defer { cleanUp() }
        #expect(AddedModelCheck.problem(at: try source()) == nil)
    }

    @Test("a missing bundle is named", arguments: ["MelSpectrogram.mlmodelc", "AudioEncoder.mlmodelc", "TextDecoder.mlmodelc"])
    func missingBundle(_ bundle: String) throws {
        defer { cleanUp() }
        let folder = try source()
        try FileManager.default.removeItem(at: folder.appendingPathComponent(bundle))
        #expect(AddedModelCheck.problem(at: folder) == .missingBundle(bundle))
    }

    @Test("a half-copied bundle, without its compiled data or with an empty weights folder, is incomplete")
    func halfCopiedBundle() throws {
        defer { cleanUp() }
        let folder = try source()
        let encoder = folder.appendingPathComponent("AudioEncoder.mlmodelc")
        try FileManager.default.removeItem(at: encoder.appendingPathComponent("weights/weight.bin"))
        #expect(AddedModelCheck.problem(at: folder) == .incompleteBundle("AudioEncoder.mlmodelc"))
        let decoder = try source("other")
        try FileManager.default.removeItem(at: decoder.appendingPathComponent("TextDecoder.mlmodelc/coremldata.bin"))
        #expect(AddedModelCheck.problem(at: decoder) == .incompleteBundle("TextDecoder.mlmodelc"))
    }

    @Test("a file is not a folder")
    func fileIsNotAFolder() throws {
        defer { cleanUp() }
        let file = root.appendingPathComponent("model.bin")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        #expect(AddedModelCheck.problem(at: file) == .notAFolder)
    }

    @Test("without a tokenizer in the folder or the cache, the missing file is named")
    func tokenizerAbsent() throws {
        defer { cleanUp() }
        let cache = store().tokenizerCacheDirectory
        let bare = try source("bare", FakeWhisperFolder(tokenizer: false, tokenizerConfig: false))
        #expect(AddedModelCheck.problem(at: bare, tokenizerCache: cache) == .missingTokenizer("tokenizer.json"))
        let halfway = try source("halfway", FakeWhisperFolder(tokenizerConfig: false))
        #expect(AddedModelCheck.problem(at: halfway, tokenizerCache: cache) == .missingTokenizer("tokenizer_config.json"))
    }

    @Test("the tokenizer cache stands in only for the same Whisper family")
    func tokenizerFromTheCache() throws {
        defer { cleanUp() }
        let store = store()
        let tiny = try source("tiny", FakeWhisperFolder(tokenizer: false, tokenizerConfig: false))
        try cacheTokenizer("openai/whisper-base", in: store)
        #expect(AddedModelCheck.problem(at: tiny, tokenizerCache: store.tokenizerCacheDirectory) == .missingTokenizer("tokenizer.json"))
        try cacheTokenizer("openai/whisper-tiny", in: store)
        #expect(AddedModelCheck.problem(at: tiny, tokenizerCache: store.tokenizerCacheDirectory) == nil)
    }

    @Test("the family comes from the decoder's vocabulary and the encoder's width, as WhisperKit tells it", arguments: [
        (51865, 384, "openai/whisper-tiny"),
        (51865, 768, "openai/whisper-small"),
        (51865, 1280, "openai/whisper-large-v2"),
        (51864, 512, "openai/whisper-base.en"),
        (51866, 1280, "openai/whisper-large-v3"),
    ])
    func family(vocabulary: Int, width: Int, repo: String) throws {
        defer { cleanUp() }
        let folder = try source(repo, FakeWhisperFolder(vocabulary: vocabulary, width: width))
        #expect(AddedModelCheck.tokenizerRepo(forModelAt: folder) == repo)
    }

    @Test("an unknown vocabulary has no family, so no cached tokenizer stands in")
    func unknownFamily() throws {
        defer { cleanUp() }
        let folder = try source("odd", FakeWhisperFolder(vocabulary: 60000))
        #expect(AddedModelCheck.tokenizerRepo(forModelAt: folder) == nil)
    }

    // MARK: - Adding and the scan

    @Test("adding copies the folder into Added Models with the cached tokenizer, and every list then has it")
    func addCopiesAndLists() throws {
        defer { cleanUp() }
        let store = store()
        try cacheTokenizer("openai/whisper-tiny", in: store)
        let folder = try source("My Whisper", FakeWhisperFolder(tokenizer: false, tokenizerConfig: false))

        let name = try store.addModel(from: folder)

        let added = store.addedModelsDirectory.appendingPathComponent("My Whisper")
        #expect(name == "My Whisper")
        #expect(store.installedURL(for: name).standardizedFileURL == added.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: added.appendingPathComponent("tokenizer.json").path))
        #expect(FileManager.default.fileExists(atPath: added.appendingPathComponent("tokenizer_config.json").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("tokenizer.json").path))
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(store.isInstalled(name))

        let scan = store.scan()
        #expect(scan.addedVariants.map(\.id) == [name])
        #expect(scan.addedVariants.first?.category == .added)
        #expect(scan.addedVariants.first?.engineID == .whisperKit)
        #expect(scan.installed.contains { $0.name == name && $0.isInstalled })
        #expect(scan.listedCatalog.contains { $0.name == name })
        #expect(scan.addedFolders.map(\.problem) == [nil])
        let hidden = try FileManager.default.contentsOfDirectory(atPath: store.addedModelsDirectory.path).filter { $0.hasPrefix(".") }
        #expect(hidden.isEmpty, "a staging copy was left behind: \(hidden)")
    }

    @Test("an English-only vocabulary keeps an added model to English")
    func englishOnly() throws {
        defer { cleanUp() }
        let store = store()
        try store.addModel(from: try source("english", FakeWhisperFolder(vocabulary: 51864)))
        #expect(store.scan().addedVariants.first?.languageScope == .only(["en"]))
    }

    @Test("adding refuses a catalog name, a name in use and a folder that fails the check, and copies nothing")
    func addRefuses() throws {
        defer { cleanUp() }
        let store = store()
        #expect(throws: AddedModelProblem.catalogName("openai_whisper-tiny")) {
            try store.addModel(from: try source("openai_whisper-tiny"))
        }
        let first = try source("mine")
        try store.addModel(from: first)
        let again = try FakeWhisperFolder().write(to: root.appendingPathComponent("Elsewhere/MINE"))
        #expect(throws: AddedModelProblem.nameInUse("MINE")) {
            try store.addModel(from: again)
        }
        let broken = try source("broken", FakeWhisperFolder(tokenizer: false))
        #expect(throws: AddedModelProblem.missingTokenizer("tokenizer.json")) {
            try store.addModel(from: broken)
        }
        let entries = try FileManager.default.contentsOfDirectory(atPath: store.addedModelsDirectory.path)
        #expect(entries == ["mine"])
    }

    @Test("a folder dropped into Added Models that fails the check shows with its problem and in no list")
    func unusableFolderIsReported() throws {
        defer { cleanUp() }
        let store = store()
        let dropped = store.addedModelsDirectory.appendingPathComponent("half")
        try FakeWhisperFolder(tokenizer: false, tokenizerConfig: false).write(to: dropped)

        let scan = store.scan()

        #expect(scan.addedFolders.map(\.name) == ["half"])
        #expect(scan.addedFolders.map(\.problem) == [.missingTokenizer("tokenizer.json")])
        #expect(scan.addedVariants.isEmpty)
        #expect(!scan.catalog.contains { $0.name == "half" })
        #expect(!scan.installed.contains { $0.name == "half" })
        #expect(!store.isInstalled("half"))
    }

    @Test("the pickers list added models last, under Added by you, and only the ones still there")
    func pickersGroup() throws {
        defer { cleanUp() }
        let folder = try source()
        let kept = ModelVariant.added(named: "Zeta", at: folder, sizeBytes: 1)
        let first = ModelVariant.added(named: "alpha", at: folder, sizeBytes: 2)
        let gone = ModelVariant.added(named: "gone", at: folder, sizeBytes: 3)
        let installed: Set<String> = ["openai_whisper-tiny", "Zeta", "alpha"]

        let groups = ModelCatalog.groupedForPicker(
            configuration: ManagedConfiguration(plistOverride: [:]),
            isInstalled: installed.contains,
            added: [kept, gone, first]
        )

        let last = try #require(groups.last)
        #expect(last.0 == .added)
        #expect(last.1.map(\.id) == ["alpha", "Zeta"])
        #expect(groups.dropLast().allSatisfy { $0.0 != .added })
        #expect(ModelCategory.added.displayName == "Added by you")
    }

    // MARK: - Loading

    @Test("loading an added model fills its tokenizer from the cache first, so the folder stands alone")
    func readyToLoadFillsTheTokenizer() throws {
        defer { cleanUp() }
        let store = store()
        let dropped = store.addedModelsDirectory.appendingPathComponent("dropped")
        try FakeWhisperFolder(tokenizer: false, tokenizerConfig: false).write(to: dropped)
        try cacheTokenizer("openai/whisper-tiny", in: store)

        let folder = try #require(try store.addedModelReadyToLoad("dropped"))

        #expect(folder.standardizedFileURL == dropped.standardizedFileURL)
        #expect(AddedModelCheck.problem(at: dropped) == nil)
        #expect(try store.addedModelReadyToLoad("openai_whisper-tiny") == nil)
        #expect(try store.addedModelReadyToLoad("nothing-here") == nil)
    }

    @Test("an added model whose tokenizer is missing or won't load stops before WhisperKit, which would fetch one")
    func loadStopsWithoutATokenizer() async throws {
        defer { cleanUp() }
        let store = store()
        try FakeWhisperFolder(tokenizer: false).write(to: store.addedModelsDirectory.appendingPathComponent("bare"))
        await #expect(throws: AddedModelProblem.missingTokenizer("tokenizer.json")) {
            try await WhisperKitTranscriber.offlineTokenizerFolder(for: "bare", in: store)
        }
        let garbled = store.addedModelsDirectory.appendingPathComponent("garbled")
        try FakeWhisperFolder().write(to: garbled)
        try Data("not json".utf8).write(to: garbled.appendingPathComponent("tokenizer.json"))
        await #expect(throws: AddedModelProblem.unreadableTokenizer("tokenizer.json")) {
            try await WhisperKitTranscriber.offlineTokenizerFolder(for: "garbled", in: store)
        }
        #expect(try await WhisperKitTranscriber.offlineTokenizerFolder(for: "openai_whisper-tiny", in: store) == nil)
    }

    @Test("a download of an added model that can't run throws its problem instead of going online")
    func downloadRefusesAnAddedModel() async throws {
        defer { cleanUp() }
        let store = store()
        try FakeWhisperFolder(tokenizer: false).write(to: store.addedModelsDirectory.appendingPathComponent("bare"))
        await #expect(throws: AddedModelProblem.missingTokenizer("tokenizer.json")) {
            _ = try await store.download(variant: "bare", registry: EngineRegistry())
        }
    }

    // MARK: - Removing

    @Test("removing moves the folder to the Trash, the unusable ones and the CLI's delete included")
    func removeMovesToTheTrash() throws {
        defer { cleanUp() }
        let probe = TrashProbe(root.appendingPathComponent("Trash"))
        let store = store(trash: probe)
        try store.addModel(from: try source("keep-me"))
        try FakeWhisperFolder(tokenizer: false).write(to: store.addedModelsDirectory.appendingPathComponent("half"))

        try store.removeAddedModel(named: "keep-me")
        try store.deleteAny(idOrPath: "half")

        #expect(probe.items.map(\.lastPathComponent).sorted() == ["half", "keep-me"])
        #expect(FileManager.default.fileExists(atPath: probe.trash.appendingPathComponent("keep-me/TextDecoder.mlmodelc").path))
        #expect(store.scan().addedFolders.isEmpty)
        #expect(throws: ParolaError.self) { try store.removeAddedModel(named: "keep-me") }
    }
}
