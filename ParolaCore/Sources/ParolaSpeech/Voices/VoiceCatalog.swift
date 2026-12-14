import Foundation
import ParolaCore

/// One pinned Hugging Face download within a voice pack: the repo at a 40-hex revision, the repo paths to
/// fetch, and the folder they install into. Repo paths land under `installDirectory/contentSubdirectory`,
/// where the revision marker sits too; the whole `installDirectory` is what a delete removes.
/// `supersededInclude` names repo paths an earlier pin installed there that this one no longer reads.
public struct VoiceDownloadPart: Hashable, Sendable {
    public let repo: String
    public let revision: String
    public let include: [String]
    public let installDirectory: String
    public let contentSubdirectory: String
    public let sizeBytes: Int64
    public let supersededInclude: [String]

    public init(
        repo: String,
        revision: String,
        include: [String],
        installDirectory: String,
        contentSubdirectory: String = "",
        sizeBytes: Int64,
        supersededInclude: [String] = []
    ) {
        self.repo = repo
        self.revision = revision
        self.include = include
        self.installDirectory = installDirectory
        self.contentSubdirectory = contentSubdirectory
        self.sizeBytes = sizeBytes
        self.supersededInclude = supersededInclude
    }
}

/// A voice a pack offers for one language, as the chooser lists it.
public struct VoiceOption: Identifiable, Hashable, Sendable {
    public enum Gender: Hashable, Sendable {
        case female
        case male
    }

    public let id: VoiceID
    public let displayName: String
    public let gender: Gender
    public let isDefault: Bool

    public init(id: VoiceID, displayName: String, gender: Gender, isDefault: Bool) {
        self.id = id
        self.displayName = displayName
        self.gender = gender
        self.isDefault = isDefault
    }
}

/// The terms a downloaded pack comes under: the licence name, the credit line it needs, whether its
/// cards must say the voice is computer-generated, and whether a download waits for the user to accept
/// the use restrictions.
public struct VoiceLicence: Hashable, Sendable {
    public let name: String
    public let attribution: String
    public let requiresSyntheticSpeechDisclosure: Bool
    public let requiresAcknowledgement: Bool

    public init(
        name: String,
        attribution: String,
        requiresSyntheticSpeechDisclosure: Bool,
        requiresAcknowledgement: Bool = false
    ) {
        self.name = name
        self.attribution = attribution
        self.requiresSyntheticSpeechDisclosure = requiresSyntheticSpeechDisclosure
        self.requiresAcknowledgement = requiresAcknowledgement
    }
}

/// A set of voices installed and removed together. `voicesByLanguage` is keyed by base language code with
/// exactly one default voice per language; it is empty for the Apple pack, whose voices are found at run
/// time. A pack with no parts owns no folder and is always installed. `gainDB` levels its voices with the
/// Apple ones before the output's limiter. `hasRenderer` is false until the engine can read with the pack,
/// which keeps its cards out of the chooser. A pack with a `maxRealTimeFactor` is offered only on a Mac that
/// renders it at least that fast (render time over audio time, measured after the download).
public struct VoicePack: Identifiable, Hashable, Sendable {
    public let id: String
    public let engine: SpeechEngineKind
    public let displayName: String
    public let sizeBytes: Int64
    public let parts: [VoiceDownloadPart]
    public let voicesByLanguage: [String: [VoiceOption]]
    public let licence: VoiceLicence?
    public let supersededInstallDirectories: [String]
    public let gainDB: Double
    public let hasRenderer: Bool
    public let maxRealTimeFactor: Double?

    public init(
        id: String,
        engine: SpeechEngineKind,
        displayName: String,
        sizeBytes: Int64,
        parts: [VoiceDownloadPart],
        voicesByLanguage: [String: [VoiceOption]],
        licence: VoiceLicence?,
        supersededInstallDirectories: [String],
        gainDB: Double = 0,
        hasRenderer: Bool = false,
        maxRealTimeFactor: Double? = nil
    ) {
        self.id = id
        self.engine = engine
        self.displayName = displayName
        self.sizeBytes = sizeBytes
        self.parts = parts
        self.voicesByLanguage = voicesByLanguage
        self.licence = licence
        self.supersededInstallDirectories = supersededInstallDirectories
        self.gainDB = gainDB
        self.hasRenderer = hasRenderer
        self.maxRealTimeFactor = maxRealTimeFactor
    }
}

/// Every voice pack Parola knows, and the neural voice it recommends per base language.
public enum VoiceCatalog {
    public static let packs: [VoicePack] = [apple, supertonic] + pocketPacks

    public static let apple = VoicePack(
        id: "apple",
        engine: .apple,
        displayName: "Apple",
        sizeBytes: 0,
        parts: [],
        voicesByLanguage: [:],
        licence: nil,
        supersededInstallDirectories: []
    )

    /// The neural packs a reading can use today.
    public static var readablePacks: [VoicePack] {
        packs.filter { $0.hasRenderer && !$0.parts.isEmpty }
    }

    public static func pack(id: String) -> VoicePack? {
        packs.first { $0.id == id }
    }

    /// The pack a neural voice belongs to; nil for Apple voices and for a pack this build doesn't know.
    public static func pack(for voice: VoiceID) -> VoicePack? {
        guard case .neural(let pack, _) = voice.kind else { return nil }
        return self.pack(id: pack)
    }

    public static func gainDB(for voice: VoiceID) -> Double {
        pack(for: voice)?.gainDB ?? 0
    }

    // MARK: - Supertonic

    /// Supertonic-3's 31 languages that Whisper also transcribes (all of them), as base codes.
    public static let supertonicLanguages: [String] = [
        "ar", "bg", "cs", "da", "de", "el", "en", "es", "et", "fi", "fr", "hi", "hr", "hu", "id", "it",
        "ja", "ko", "lt", "lv", "nl", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "tr", "uk", "vi",
    ]

    public static let supertonicPackID = "supertonic-3"

    static let supertonicVoiceNames = ["F1", "F2", "F3", "F4", "F5", "M1", "M2", "M3", "M4", "M5"]

    public static let supertonic: VoicePack = {
        let part = VoiceDownloadPart(
            repo: "FluidInference/supertonic-3-coreml",
            revision: "2b5b939dfa1bca362c5212dcafeb8aadde90b1bc",
            include: [
                "TextEncoder_v2.mlmodelc/",
                "DurationPredictor_v2.mlmodelc/",
                "Vocoder.mlmodelc/",
                "VectorEstimatorVariants/VectorEstimator_v2_L128_int4.mlmodelc/",
                "VectorEstimatorVariants/VectorEstimator_v2_L256_int4.mlmodelc/",
                "VectorEstimatorVariants/VectorEstimator_v2_L512_int4.mlmodelc/",
                "tts.json",
                "unicode_indexer.json",
            ] + supertonicVoiceNames.map { "voice_styles/\($0).json" },
            installDirectory: "FluidInference/supertonic-3",
            sizeBytes: 171_659_818,
            supersededInclude: [
                "TextEncoder.mlmodelc/",
                "DurationPredictor.mlmodelc/",
                "VectorEstimatorVariants/VectorEstimator_L128_int4.mlmodelc/",
                "VectorEstimatorVariants/VectorEstimator_L256_int4.mlmodelc/",
                "VectorEstimatorVariants/VectorEstimator_L512_int4.mlmodelc/",
            ]
        )
        func option(_ name: String, _ gender: VoiceOption.Gender, isDefault: Bool) -> VoiceOption {
            VoiceOption(
                id: VoiceID.neural(pack: supertonicPackID, voice: name)!,
                displayName: name, gender: gender, isDefault: isDefault
            )
        }
        return VoicePack(
            id: supertonicPackID,
            engine: .supertonic,
            displayName: "Supertonic-3",
            sizeBytes: part.sizeBytes,
            parts: [part],
            voicesByLanguage: Dictionary(uniqueKeysWithValues: supertonicLanguages.map {
                ($0, [option("F1", .female, isDefault: true), option("M1", .male, isDefault: false)])
            }),
            licence: VoiceLicence(
                name: "BigScience OpenRAIL-M",
                attribution: "Supertonic-3 by Supertone, BigScience OpenRAIL-M, Core ML conversion by FluidInference",
                requiresSyntheticSpeechDisclosure: true,
                requiresAcknowledgement: true
            ),
            supersededInstallDirectories: [],
            gainDB: 6.0,
            hasRenderer: true
        )
    }()

    // MARK: - Pocket

    private static let pocketRevision = "91748676fe3c8b2eb3007b3125253bcd898202c3"

    private static let pocketLicence = VoiceLicence(
        name: "CC BY 4.0",
        attribution: "Pocket TTS by Kyutai, CC BY 4.0, Core ML conversion by FluidInference",
        requiresSyntheticSpeechDisclosure: true
    )

    private struct PocketSpec {
        let language: String
        let model: String
        let code: String
        let displayName: String
        let sizeBytes: Int64
        let gainDB: Double
        let voices: [(name: String, displayName: String, gender: VoiceOption.Gender)]
    }

    private static let pocketSpecs = [
        PocketSpec(language: "italian", model: "italian", code: "it", displayName: "Pocket TTS Italian", sizeBytes: 292_848_682, gainDB: 5.5, voices: [("giovanni", "Giovanni", .male)]),
        PocketSpec(language: "english", model: "english", code: "en", displayName: "Pocket TTS English", sizeBytes: 301_696_583, gainDB: 0.0, voices: [("alba", "Alba", .female), ("michael", "Michael", .male)]),
        PocketSpec(language: "spanish", model: "spanish", code: "es", displayName: "Pocket TTS Spanish", sizeBytes: 294_176_612, gainDB: 3.0, voices: [("lola", "Lola", .female)]),
        PocketSpec(language: "german", model: "german", code: "de", displayName: "Pocket TTS German", sizeBytes: 294_470_465, gainDB: 5.0, voices: [("juergen", "Jürgen", .male)]),
        PocketSpec(language: "portuguese", model: "portuguese", code: "pt", displayName: "Pocket TTS Portuguese", sizeBytes: 294_422_471, gainDB: 7.5, voices: [("rafael", "Rafael", .male)]),
        PocketSpec(language: "french", model: "french_24l", code: "fr", displayName: "Pocket TTS French", sizeBytes: 1_002_878_971, gainDB: 1.0, voices: [("estelle", "Estelle", .female)]),
    ]

    public static let pocketPacks: [VoicePack] = pocketSpecs.map { spec in
        let packID = "pocket-tts-\(spec.language)"
        let root = "v2.1/\(spec.model)/"
        let part = VoiceDownloadPart(
            repo: "FluidInference/pocket-tts-coreml",
            revision: pocketRevision,
            include: [
                root + "cond_prefill.mlmodelc/",
                root + "flowlm_stepv2.mlmodelc/",
                root + "flow_decoder_fused.mlmodelc/",
                root + "mimi_decoder.mlmodelc/",
                root + "constants_bin/text_embed_table.bin",
                root + "constants_bin/tokenizer.model",
                root + "constants_bin/bos_emb.bin",
                root + "constants_bin/bos_before_voice.bin",
            ] + spec.voices.map { root + "constants_bin/\($0.name).safetensors" },
            installDirectory: "FluidInference/\(packID)",
            contentSubdirectory: "Models/pocket-tts",
            sizeBytes: spec.sizeBytes
        )
        let options = spec.voices.enumerated().map { index, voice in
            VoiceOption(
                id: VoiceID.neural(pack: packID, voice: voice.name)!,
                displayName: voice.displayName,
                gender: voice.gender, isDefault: index == 0
            )
        }
        return VoicePack(
            id: packID,
            engine: .pocket,
            displayName: spec.displayName,
            sizeBytes: part.sizeBytes,
            parts: [part],
            voicesByLanguage: [spec.code: options],
            licence: pocketLicence,
            supersededInstallDirectories: [],
            gainDB: spec.gainDB,
            hasRenderer: true,
            maxRealTimeFactor: spec.language == "french" ? 0.9 : nil
        )
    }

    // MARK: - Recommended

    public static let recommended: [String: VoiceID] = {
        var table = Dictionary(uniqueKeysWithValues: supertonicLanguages.map {
            ($0, VoiceID.neural(pack: supertonicPackID, voice: "F1")!)
        })
        table["it"] = VoiceID.neural(pack: "pocket-tts-italian", voice: "giovanni")!
        return table
    }()
}
