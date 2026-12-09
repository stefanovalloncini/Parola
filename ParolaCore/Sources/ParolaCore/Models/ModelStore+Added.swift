import Foundation

extension ModelStore {
    public static let addedModelsFolderName = "Added Models"

    /// The folder in the models folder that holds the models the person added, one folder each. Only it is scanned for them.
    public var addedModelsDirectory: URL {
        directory.appendingPathComponent(Self.addedModelsFolderName, isDirectory: true)
    }

    /// Where WhisperKit keeps the tokenizers it downloaded for Parola's own Whisper models, in the hub's layout.
    var tokenizerCacheDirectory: URL {
        directory.appendingPathComponent("models", isDirectory: true)
    }

    /// The folder of the added model with this name, whether or not it passes the check; nil when there is none.
    public func addedModelURL(named name: String) -> URL? {
        guard Self.isPlainFolderName(name) else { return nil }
        let url = addedModelsDirectory.appendingPathComponent(name, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        return url
    }

    /// Why the added model with this name can't run; nil when it can or when no added model has the name.
    public func addedModelProblem(_ name: String) -> AddedModelProblem? {
        guard ModelCatalog.shippedVariant(id: name) == nil, let folder = addedModelURL(named: name) else { return nil }
        return AddedModelCheck.problem(at: folder, tokenizerCache: tokenizerCacheDirectory)
    }

    /// Checks `source`, then copies it into Added Models under its own folder name, as a clone when both sit on one
    /// APFS volume. The tokenizer files it lacks come from Parola's tokenizer cache, so the copy needs nothing else.
    /// Returns the added model's name. Throws ``AddedModelProblem`` when the folder can't run or its name is taken.
    @discardableResult
    public func addModel(from source: URL) throws -> String {
        let source = source.resolvingSymlinksInPath().standardizedFileURL
        let name = source.lastPathComponent
        guard Self.isPlainFolderName(name) else { throw AddedModelProblem.notAFolder }
        if ModelCatalog.all.contains(where: { $0.id.lowercased() == name.lowercased() }) {
            throw AddedModelProblem.catalogName(name)
        }
        if addedModelNames().contains(name.lowercased()) { throw AddedModelProblem.nameInUse(name) }
        if let problem = AddedModelCheck.problem(at: source, tokenizerCache: tokenizerCacheDirectory) { throw problem }

        let fileManager = FileManager.default
        let staging = addedModelsDirectory.appendingPathComponent(".adding-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: addedModelsDirectory, withIntermediateDirectories: true)
            if clonefile(source.path, staging.path, 0) != 0 {
                try fileManager.copyItem(at: source, to: staging)
            }
            try copyCachedTokenizer(into: staging)
            if let problem = AddedModelCheck.problem(at: staging) { throw problem }
            let destination = addedModelsDirectory.appendingPathComponent(name, isDirectory: true)
            guard !fileManager.fileExists(atPath: destination.path) else { throw AddedModelProblem.nameInUse(name) }
            try fileManager.moveItem(at: staging, to: destination)
        } catch {
            try? fileManager.removeItem(at: staging)
            if error is AddedModelProblem { throw error }
            ParolaLog.error(.models, "adding a model folder failed", [.error: .error(error)])
            throw ParolaError.ioError("Couldn't copy \(name) into the models folder: \(error.localizedDescription)")
        }
        ParolaLog.info(.models, "added a model folder")
        return name
    }

    /// Moves an added model's folder to the Trash, the ones that fail the check included.
    public func removeAddedModel(named name: String) throws {
        guard let folder = addedModelURL(named: name) else { throw ParolaError.modelNotFound(name) }
        do {
            try moveToTrash(folder)
        } catch {
            ParolaLog.error(.models, "moving an added model to the Trash failed", [.error: .error(error)])
            throw ParolaError.ioError("Couldn't move \(name) to the Trash: \(error.localizedDescription)")
        }
    }

    /// An added model's folder with the cache's tokenizer copied in, or nil for any other name; throws when it can't run.
    func addedModelReadyToLoad(_ name: String) throws -> URL? {
        guard ModelCatalog.shippedVariant(id: name) == nil, let folder = addedModelURL(named: name) else { return nil }
        if let problem = AddedModelCheck.problem(at: folder, tokenizerCache: tokenizerCacheDirectory) { throw problem }
        try copyCachedTokenizer(into: folder)
        if let problem = AddedModelCheck.problem(at: folder) { throw problem }
        return folder
    }

    private func copyCachedTokenizer(into folder: URL) throws {
        guard let cached = AddedModelCheck.cachedTokenizerFolder(for: folder, in: tokenizerCacheDirectory) else { return }
        for file in AddedModelCheck.missingTokenizerFiles(in: folder, tokenizerCache: nil) {
            let from = cached.appendingPathComponent(file)
            guard FileManager.default.fileExists(atPath: from.path) else { continue }
            try FileManager.default.copyItem(at: from, to: folder.appendingPathComponent(file))
        }
    }

    private func addedModelNames() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: addedModelsDirectory.path)) ?? []
        return Set(names.map { $0.lowercased() })
    }

    private static func isPlainFolderName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/")
    }
}
