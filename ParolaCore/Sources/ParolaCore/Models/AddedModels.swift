import Foundation

/// Why a folder can't run as a model the person added. The description is the English the CLI prints; the app words
/// each case itself.
public enum AddedModelProblem: Error, LocalizedError, CustomStringConvertible, Sendable, Hashable, Codable {
    case notAFolder
    /// One of the three compiled Whisper bundles is missing, named with its extension.
    case missingBundle(String)
    /// A bundle that holds only part of its files, as one whose copy stopped does.
    case incompleteBundle(String)
    /// A tokenizer file that neither the folder nor Parola's tokenizer cache has.
    case missingTokenizer(String)
    /// A tokenizer file that is there but doesn't load.
    case unreadableTokenizer(String)
    /// The folder is named like a model Parola downloads itself.
    case catalogName(String)
    /// An added model already has this name.
    case nameInUse(String)

    public var description: String {
        switch self {
        case .notAFolder:
            return "Choose a folder that holds a WhisperKit model."
        case .missingBundle(let file):
            return "The folder has no \(file), so it isn't a WhisperKit model Parola can run."
        case .incompleteBundle(let file):
            return "\(file) is only partly there, so copy the model folder again and add the new copy."
        case .missingTokenizer(let file):
            return "The folder has no \(file), so copy \(file) from where the model came from next to its other files and add it again."
        case .unreadableTokenizer(let file):
            return "\(file) in the model's folder doesn't load, so copy it again from where the model came from."
        case .catalogName(let name):
            return "Parola already has a model named \(name), so rename the folder and add it again."
        case .nameInUse(let name):
            return "You already added a model named \(name), so rename the folder or remove that model first."
        }
    }

    public var errorDescription: String? { description }
}

/// A folder in Added Models, with the reason it can't run when it can't.
public struct AddedModelFolder: Sendable, Hashable, Identifiable {
    public let name: String
    public let url: URL
    public let problem: AddedModelProblem?

    public var id: String { name }

    public init(name: String, url: URL, problem: AddedModelProblem?) {
        self.name = name
        self.url = url
        self.problem = problem
    }
}

/// The test a folder passes before Parola lists or loads it as an added model. It reads the folder and Parola's
/// tokenizer cache only, never the network.
public enum AddedModelCheck {
    static let bundles = ["MelSpectrogram.mlmodelc", "AudioEncoder.mlmodelc", "TextDecoder.mlmodelc"]
    static let tokenizerFiles = ["tokenizer.json", "tokenizer_config.json"]

    /// The first reason `folder` can't run, or nil when it can. A tokenizer file the folder lacks counts as there when
    /// `tokenizerCache` holds it for the model's Whisper family.
    public static func problem(at folder: URL, tokenizerCache: URL? = nil) -> AddedModelProblem? {
        guard isDirectory(folder) else { return .notAFolder }
        for bundle in bundles {
            let url = folder.appendingPathComponent(bundle, isDirectory: true)
            guard isDirectory(url) else { return .missingBundle(bundle) }
            guard compiledBundleIsComplete(url) else { return .incompleteBundle(bundle) }
        }
        return missingTokenizerFiles(in: folder, tokenizerCache: tokenizerCache).first.map(AddedModelProblem.missingTokenizer)
    }

    static func missingTokenizerFiles(in folder: URL, tokenizerCache: URL?) -> [String] {
        let cached = tokenizerCache.flatMap { cachedTokenizerFolder(for: folder, in: $0) }
        return tokenizerFiles.filter { file in
            !fileExists(folder.appendingPathComponent(file)) && !(cached.map { fileExists($0.appendingPathComponent(file)) } ?? false)
        }
    }

    /// Where WhisperKit's hub layout keeps the tokenizer of this model's family under `cache`.
    static func cachedTokenizerFolder(for model: URL, in cache: URL) -> URL? {
        tokenizerRepo(forModelAt: model).map { cache.appendingPathComponent($0, isDirectory: true) }
    }

    /// The tokenizer WhisperKit picks, from the decoder vocabulary and encoder width it reads off the loaded model.
    static func tokenizerRepo(forModelAt folder: URL) -> String? {
        guard let vocabulary = outputShape(of: "TextDecoder", named: "logits", in: folder)?.last,
              let encoder = outputShape(of: "AudioEncoder", named: "encoder_output_embeds", in: folder), encoder.count > 1
        else { return nil }
        let sizes = [384: "tiny", 512: "base", 768: "small", 1024: "medium"]
        switch vocabulary {
        case 51866: return "openai/whisper-large-v3"
        case 51865: return "openai/whisper-" + (encoder[1] == 1280 ? "large-v2" : sizes[encoder[1]] ?? "base")
        case 51864: return "openai/whisper-" + (sizes[encoder[1]] ?? "base") + ".en"
        default: return nil
        }
    }

    /// Where WhisperKit looks for a tokenizer when handed `folder` for both model and tokenizer: it and the hub layout under it.
    static func tokenizerFoldersWhisperKitReads(in folder: URL) -> [URL] {
        let hub = folder.appendingPathComponent("models/openai", isDirectory: true)
        let nested = (try? FileManager.default.contentsOfDirectory(at: hub, includingPropertiesForKeys: nil)) ?? []
        return ([folder] + nested).filter { fileExists($0.appendingPathComponent("tokenizer.json")) }
    }

    /// An interrupted copy leaves a `.mlmodelc` with an empty `weights` folder, which fails to load with a parse error.
    static func compiledBundleIsComplete(_ bundle: URL) -> Bool {
        guard fileExists(bundle.appendingPathComponent("coremldata.bin")) else { return false }
        let weights = bundle.appendingPathComponent("weights", isDirectory: true)
        guard isDirectory(weights) else { return true }
        return !((try? FileManager.default.contentsOfDirectory(atPath: weights.path)) ?? []).isEmpty
    }

    private struct BundleMetadata: Decodable {
        struct Output: Decodable {
            let name: String
            let shape: String?
        }

        let outputSchema: [Output]?
    }

    private static func outputShape(of bundle: String, named output: String, in folder: URL) -> [Int]? {
        let url = folder.appendingPathComponent("\(bundle).mlmodelc/metadata.json")
        guard let data = try? Data(contentsOf: url),
              let metadata = try? JSONDecoder().decode([BundleMetadata].self, from: data),
              let shape = metadata.first?.outputSchema?.first(where: { $0.name == output })?.shape
        else { return nil }
        let dimensions = shape.split { !$0.isNumber }.compactMap { Int($0) }
        return dimensions.isEmpty ? nil : dimensions
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private static func fileExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }
}

extension ModelVariant {
    /// An added folder as the pickers show it: its folder name, WhisperKit, and English only when its vocabulary is.
    static func added(named name: String, at folder: URL, sizeBytes: Int64) -> ModelVariant {
        let englishOnly = AddedModelCheck.tokenizerRepo(forModelAt: folder)?.hasSuffix(".en") == true
        return ModelVariant(
            id: name,
            displayName: name,
            tagline: "A WhisperKit model folder you added",
            engineID: .whisperKit,
            sizeBytes: sizeBytes,
            downloadSource: ModelDownloadSource(
                huggingFaceRepo: "",
                subpath: "",
                installDirectory: "../\(ModelStore.addedModelsFolderName)/\(name)"
            ),
            category: .added,
            speedTier: .balanced,
            qualityTier: .good,
            languageScope: englishOnly ? .only(["en"]) : nil
        )
    }
}
