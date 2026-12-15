import Foundation

public enum ModelCategory: String, CaseIterable, Sendable, Hashable, Codable {
    case recommended
    case fastest
    case mostAccurate
    case compact
    case specialized
    /// Folders the person added themselves; always listed last.
    case added

    public var displayName: String {
        switch self {
        case .recommended: return "Recommended"
        case .fastest: return "Fastest"
        case .mostAccurate: return "Highest accuracy"
        case .compact: return "Smallest"
        case .specialized: return "Specialized"
        case .added: return "Added by you"
        }
    }

    public var sortOrder: Int {
        switch self {
        case .recommended: return 0
        case .fastest: return 1
        case .mostAccurate: return 2
        case .compact: return 3
        case .specialized: return 4
        case .added: return 5
        }
    }
}

public enum SpeedTier: Int, Sendable, Hashable, Codable, Comparable {
    case slow = 1
    case balanced = 2
    case fast = 3
    case fastest = 4

    public static func < (lhs: SpeedTier, rhs: SpeedTier) -> Bool { lhs.rawValue < rhs.rawValue }
}

public enum QualityTier: Int, Sendable, Hashable, Codable, Comparable {
    case good = 1
    case better = 2
    case best = 3

    public static func < (lhs: QualityTier, rhs: QualityTier) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// The commit a model's files come from and the repo paths fetched at it: a folder when an entry ends in "/", else one file.
/// Files land at their repo paths under the install directory, beside a marker naming the commit.
public struct ModelDownloadPin: Sendable, Hashable, Codable {
    public let revision: String
    public let include: [String]

    public init(revision: String, include: [String]) {
        self.revision = revision
        self.include = include
    }
}

public struct ModelDownloadSource: Sendable, Hashable, Codable {
    public let huggingFaceRepo: String
    public let subpath: String
    /// Directory under `<store>/models` that holds the installed files, defaulting to `repo/subpath`.
    /// FluidAudio-backed engines override it: their downloader writes to a folder name of its own choosing.
    public let installDirectory: String
    /// Directories under `<store>/models` an earlier release installed this variant into. They hold
    /// weights the current entry no longer uses, so the store reports them as removable leftovers.
    public let supersededInstallDirectories: [String]
    /// Set for a model fetched at one commit: it counts as installed only with that commit's files. Nil fetches the repo's head.
    public let pin: ModelDownloadPin?

    public init(
        huggingFaceRepo: String,
        subpath: String,
        installDirectory: String? = nil,
        supersededInstallDirectories: [String] = [],
        pin: ModelDownloadPin? = nil
    ) {
        self.huggingFaceRepo = huggingFaceRepo
        self.subpath = subpath
        self.installDirectory = installDirectory
            ?? [huggingFaceRepo, subpath].filter { !$0.isEmpty }.joined(separator: "/")
        self.supersededInstallDirectories = supersededInstallDirectories
        self.pin = pin
    }

    /// The name an engine's own downloader is handed: the repo folder when this source names one,
    /// otherwise the catalog id, which is what a downloader with no subpath resolves its own
    /// directory from.
    public func downloadName(defaultingTo variantID: String) -> String {
        subpath.isEmpty ? variantID : subpath
    }
}

public struct ModelVariant: Sendable, Hashable, Identifiable, Codable {
    public let id: String
    public let displayName: String
    public let tagline: String
    public let engineID: EngineID
    /// What the install takes on disk: the files this variant needs, not the size of the repository
    /// they are fetched from, which can hold several formats of the same weights.
    public let sizeBytes: Int64
    public let downloadSource: ModelDownloadSource
    public let category: ModelCategory
    public let speedTier: SpeedTier
    public let qualityTier: QualityTier
    public let languageScope: SupportedLanguages?
    /// Decoder depth of the checkpoint this entry promises, read back from the installed
    /// `config.json`. Set it where a repo folder could plausibly hold a different model than its
    /// name suggests; a directory that disagrees reads as needing a fresh download.
    public let expectedDecoderLayers: Int?
    /// Memory the model needs to run well. The lists that offer downloads leave it out on a Mac with less; one already
    /// downloaded still runs there, only slowly.
    public let minimumMemoryBytes: Int64?
    public let badges: [String]

    public init(
        id: String,
        displayName: String,
        tagline: String,
        engineID: EngineID,
        sizeBytes: Int64,
        downloadSource: ModelDownloadSource,
        category: ModelCategory,
        speedTier: SpeedTier,
        qualityTier: QualityTier,
        languageScope: SupportedLanguages? = nil,
        expectedDecoderLayers: Int? = nil,
        minimumMemoryBytes: Int64? = nil,
        badges: [String] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.tagline = tagline
        self.engineID = engineID
        self.sizeBytes = sizeBytes
        self.downloadSource = downloadSource
        self.category = category
        self.speedTier = speedTier
        self.qualityTier = qualityTier
        self.languageScope = languageScope
        self.expectedDecoderLayers = expectedDecoderLayers
        self.minimumMemoryBytes = minimumMemoryBytes
        self.badges = badges
    }

    /// False on a Mac whose `memory` is under ``minimumMemoryBytes``.
    public func runs(withMemory memory: UInt64) -> Bool {
        minimumMemoryBytes.map { memory >= UInt64($0) } ?? true
    }
}

extension SupportedLanguages: Codable {
    private enum Kind: String, Codable { case all, only }
    private enum CodingKeys: String, CodingKey { case kind, codes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .kind) {
        case .all: self = .all
        case .only: self = .only(try c.decode(Set<String>.self, forKey: .codes))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .all:
            try c.encode(Kind.all, forKey: .kind)
        case .only(let codes):
            try c.encode(Kind.only, forKey: .kind)
            try c.encode(codes, forKey: .codes)
        }
    }
}
