import Foundation
import FluidAudio
#if os(iOS)
import Speech
#endif
import os

public enum ModelCatalog {
    /// Turbo before Apple Speech: both are `.recommended`, and `defaultModelID()` walks this
    /// order to pick the first one that's installed.
    public static let all: [ModelVariant] = curated + appleSpeechVariants()

    private static let publishedAdded = OSAllocatedUnfairLock<[ModelVariant]>(initialState: [])

    /// The model folders the person added, as the shared store's last scan found them; empty until one has run.
    /// They are never part of `all`, which download and disk code reads, so nothing fetches one.
    public static var added: [ModelVariant] { publishedAdded.withLock { $0 } }

    static func publishAdded(_ variants: [ModelVariant]) {
        publishedAdded.withLock { $0 = variants }
    }

    private static func appleSpeechVariants() -> [ModelVariant] {
        guard #available(macOS 26.0, iOS 26.0, *) else { return [] }
        return [
            ModelVariant(
                id: AppleSpeechTranscriber.syntheticModelID,
                displayName: "Apple Speech (system)",
                tagline: "Built in · no download · 50+ languages",
                engineID: .appleSpeech,
                sizeBytes: 0,
                downloadSource: ModelDownloadSource(
                    huggingFaceRepo: "apple/speech-analyzer",
                    subpath: ""
                ),
                category: .recommended,
                speedTier: .fastest,
                qualityTier: .better,
                badges: ["No download", "System"]
            )
        ]
    }

    private static let curated: [ModelVariant] = [
        ModelVariant(
            id: "openai_whisper-large-v3_turbo",
            displayName: "Whisper Large v3 Turbo",
            tagline: "Best balance for most people",
            engineID: .whisperKit,
            sizeBytes: 1_600_000_000,
            downloadSource: whisperKitSource(
                "openai_whisper-large-v3-v20240930",
                replacing: ["openai_whisper-large-v3_turbo"]
            ),
            category: .recommended,
            speedTier: .fast,
            qualityTier: .best,
            expectedDecoderLayers: 4,
            minimumMemoryBytes: largeWhisperMemoryBytes,
            badges: ["Multilingual", "Recommended"]
        ),
        ModelVariant(
            id: ultraID,
            displayName: "Parakeet TDT Ultra",
            tagline: "The fastest, in 25 languages",
            engineID: .parakeet,
            sizeBytes: 632_162_964,
            downloadSource: ModelDownloadSource(
                huggingFaceRepo: "FluidInference/parakeet-ultra-coreml",
                subpath: "",
                installDirectory: "FluidInference/\(Repo.parakeetUltra.folderName)",
                pin: ModelDownloadPin(
                    revision: "95eaa59a39d4394f047a4dc5cce480388a60d1b6",
                    include: ModelNames.ASR.requiredModelsV3().sorted().map { $0 + "/" } + [ModelNames.ASR.vocabularyFile]
                )
            ),
            category: .fastest,
            speedTier: .fastest,
            qualityTier: .better,
            languageScope: .only(ParakeetLanguages.v3),
            badges: ["Multilingual", "Fastest"]
        ),
        ModelVariant(
            id: "nvidia_parakeet-tdt-0.6b-v2",
            displayName: "Parakeet TDT 0.6B v2",
            tagline: "English-only, the earlier Parakeet",
            engineID: .parakeet,
            sizeBytes: 600_000_000,
            downloadSource: ModelDownloadSource(
                huggingFaceRepo: "FluidInference/parakeet-tdt-0.6b-v2-coreml",
                subpath: "",
                installDirectory: "FluidInference/\(Repo.parakeetV2.folderName)",
                supersededInstallDirectories: ["FluidInference/parakeet-tdt-0.6b-v2-coreml"]
            ),
            category: .fastest,
            speedTier: .fastest,
            qualityTier: .better,
            languageScope: .only(["en"]),
            badges: ["English", "Fastest"]
        ),
        ModelVariant(
            id: "nvidia_parakeet-tdt-0.6b-v3",
            displayName: "Parakeet TDT 0.6B v3",
            tagline: "Fast, in 25 languages",
            engineID: .parakeet,
            sizeBytes: 483_000_000,
            downloadSource: ModelDownloadSource(
                huggingFaceRepo: "FluidInference/parakeet-tdt-0.6b-v3-coreml",
                subpath: "",
                installDirectory: "FluidInference/\(Repo.parakeetV3.folderName)"
            ),
            category: .fastest,
            speedTier: .fastest,
            qualityTier: .better,
            languageScope: .only(ParakeetLanguages.v3),
            badges: ["Multilingual", "Fastest"]
        ),
        ModelVariant(
            id: "openai_whisper-large-v3",
            displayName: "Whisper Large v3",
            tagline: "Highest-accuracy multilingual",
            engineID: .whisperKit,
            sizeBytes: 3_000_000_000,
            downloadSource: whisperKitSource("openai_whisper-large-v3"),
            category: .mostAccurate,
            speedTier: .balanced,
            qualityTier: .best,
            minimumMemoryBytes: 16 << 30,
            badges: ["Multilingual"]
        ),
        ModelVariant(
            id: cohereID,
            displayName: "Cohere Transcribe 2.0 Nano",
            tagline: "Most accurate on distant voices",
            engineID: .cohere,
            sizeBytes: 585_262_001,
            downloadSource: ModelDownloadSource(
                huggingFaceRepo: "FluidInference/cohere-transcribe-2.0-nano-coreml",
                subpath: "",
                pin: ModelDownloadPin(
                    revision: "79acae34e5ca9a7f6c21615788db8fd67305423e",
                    include: CohereTranscriber.repoFiles
                )
            ),
            category: .mostAccurate,
            speedTier: .fast,
            qualityTier: .best,
            languageScope: .only(CohereLanguages.transcribe2),
            badges: ["Multilingual"]
        ),
        ModelVariant(
            id: "openai_whisper-tiny",
            displayName: "Whisper Tiny",
            tagline: "Smallest, fastest Whisper",
            engineID: .whisperKit,
            sizeBytes: 75_000_000,
            downloadSource: whisperKitSource("openai_whisper-tiny"),
            category: .compact,
            speedTier: .fastest,
            qualityTier: .good,
            badges: ["Multilingual", "75 MB"]
        ),
        ModelVariant(
            id: "openai_whisper-base",
            displayName: "Whisper Base",
            tagline: "Small, multilingual",
            engineID: .whisperKit,
            sizeBytes: 145_000_000,
            downloadSource: whisperKitSource("openai_whisper-base"),
            category: .compact,
            speedTier: .fastest,
            qualityTier: .good,
            badges: ["Multilingual"]
        ),
        ModelVariant(
            id: "openai_whisper-small",
            displayName: "Whisper Small",
            tagline: "More accurate than Tiny and Base",
            engineID: .whisperKit,
            sizeBytes: 480_000_000,
            downloadSource: whisperKitSource("openai_whisper-small"),
            category: .compact,
            speedTier: .fast,
            qualityTier: .good,
            badges: ["Multilingual"]
        ),
        ModelVariant(
            id: "openai_whisper-tiny.en",
            displayName: "Whisper Tiny (English)",
            tagline: "Smallest English-only Whisper",
            engineID: .whisperKit,
            sizeBytes: 75_000_000,
            downloadSource: whisperKitSource("openai_whisper-tiny.en"),
            category: .specialized,
            speedTier: .fastest,
            qualityTier: .good,
            languageScope: .only(["en"]),
            badges: ["English", "75 MB"]
        ),
        ModelVariant(
            id: "distil-whisper_distil-large-v3",
            displayName: "Distil Whisper Large v3",
            tagline: "English-only fast Whisper",
            engineID: .whisperKit,
            sizeBytes: 1_500_000_000,
            downloadSource: whisperKitSource("distil-whisper_distil-large-v3"),
            category: .specialized,
            speedTier: .fast,
            qualityTier: .better,
            languageScope: .only(["en"]),
            minimumMemoryBytes: largeWhisperMemoryBytes,
            badges: ["English"]
        )
    ]

    /// `replacing` names repo folders an earlier release installed this variant from.
    private static func whisperKitSource(
        _ id: String,
        replacing supersededIDs: [String] = []
    ) -> ModelDownloadSource {
        let repo = "argmaxinc/whisperkit-coreml"
        return ModelDownloadSource(
            huggingFaceRepo: repo,
            subpath: id,
            supersededInstallDirectories: supersededIDs.map { "\(repo)/\($0)" }
        )
    }

    /// Midway between a phone with 6 GB (about 5.7 GiB reported) and one with 8 GB (about 7.45 GiB).
    public static let smallPhoneMemoryBytes: UInt64 = 13 << 29

    /// A large Whisper held over 4 GB while a batch ran on a Mac, and iOS ends an app well before it has all of a phone's memory.
    #if os(iOS)
    private static let largeWhisperMemoryBytes: Int64? = Int64(smallPhoneMemoryBytes)
    #else
    private static let largeWhisperMemoryBytes: Int64? = nil
    #endif

    /// The memory the lists go by when their caller names none: the iPhone's or iPad's own; a Mac's lists name it themselves.
    public static var deviceMemory: UInt64? {
        #if os(iOS)
        ProcessInfo.processInfo.physicalMemory
        #else
        nil
        #endif
    }

    /// Whether the system can run Apple Speech here. Asked on iPhone and iPad only: an iPhone 11 can't, and no Simulator can.
    public static var appleSpeechRunsHere: Bool {
        #if os(iOS)
        guard #available(iOS 26.0, *) else { return false }
        return SpeechTranscriber.isAvailable
        #else
        return true
        #endif
    }

    /// Last-resort model when nothing better is known: smallest multilingual Whisper.
    public static let fallbackModelID = "openai_whisper-tiny"

    public static let ultraID = "moondream_parakeet-ultra"
    public static let cohereID = "cohere_transcribe-2.0-nano"
    static let parakeetV3ID = "nvidia_parakeet-tdt-0.6b-v3"
    static let parakeetV2ID = "nvidia_parakeet-tdt-0.6b-v2"

    /// The model to use when the caller doesn't name one: the managed default if set, else the
    /// first allowed `.recommended` variant that's actually installed (catalogue order, so Turbo
    /// wins over Apple Speech when both are installed), else Apple Speech — it needs no download. Where the system can't
    /// run Apple Speech, the smallest Whisper stands in for it.
    public static func defaultModelID(
        configuration: ManagedConfiguration = .shared,
        appleSpeechRuns: Bool = ModelCatalog.appleSpeechRunsHere,
        isInstalled: (String) -> Bool = { ModelStore.shared.isInstalled($0) }
    ) -> String {
        if let managed = configuration.defaultModel, variant(id: managed) != nil {
            return managed
        }
        let allowed = configuration.filterAllowed(all).filter { appleSpeechRuns || $0.engineID != .appleSpeech }
        let recommended = allowed.filter { $0.category == .recommended }
        if let installed = recommended.first(where: { isInstalled($0.id) }) {
            return installed.id
        }
        if allowed.contains(where: { $0.id == AppleSpeechTranscriber.syntheticModelID }) {
            return AppleSpeechTranscriber.syntheticModelID
        }
        if !appleSpeechRuns, allowed.contains(where: { $0.id == fallbackModelID }) { return fallbackModelID }
        return allowed.first?.id ?? fallbackModelID
    }

    /// The default adjusted for a specific request: when the plain default can't honor
    /// diarization or translation (Apple Speech can't translate), falls back to the Whisper that can.
    public static func defaultModelID(
        for options: TranscriptionOptions,
        configuration: ManagedConfiguration = .shared,
        isInstalled: (String) -> Bool = { ModelStore.shared.isInstalled($0) }
    ) -> String {
        let id = defaultModelID(configuration: configuration, isInstalled: isInstalled)
        guard let caps = staticCapabilities(forID: id) else { return id }
        if options.diarize && !caps.supportsDiarization { return fallbackModelID }
        if options.task == .translate && !caps.supportsTranslate { return fallbackModelID }
        return id
    }

    /// A model Parola ships or one the person added.
    public static func variant(id: String) -> ModelVariant? {
        shippedVariant(id: id) ?? added.first { $0.id == id }
    }

    /// A model Parola ships, never one the person added: the lookup for anything that downloads, deletes or logs by id.
    public static func shippedVariant(id: String) -> ModelVariant? {
        all.first { $0.id == id }
    }

    /// Whether a live session of `purpose` can run on this model. Record needs the batch segmentation, word
    /// timings and diarization a saved take carries, which only Whisper's live decode gives; dictation and captions
    /// need text only, so Parakeet serves them too. A model that reads files only serves none. Ids outside the
    /// catalog are legacy WhisperKit directories.
    public static func canStream(id: String, for purpose: StreamingPurpose) -> Bool {
        guard !readsFilesOnly(id: id) else { return false }
        let engine = variant(id: id)?.engineID ?? .whisperKit
        switch purpose {
        case .take: return engine == .whisperKit
        case .dictation: return engine == .whisperKit || engine == .parakeet
        case .captions: return true
        }
    }

    /// A model for files and finished takes only: no live text, no dictation, no streaming take.
    public static func readsFilesOnly(id: String) -> Bool {
        variant(id: id)?.engineID == .cohere
    }

    /// Whether a take on this model can show its words as it records, from a live session beside its capture, while the
    /// full pass at Stop still writes its transcript: Parakeet, in a language the model speaks. A Whisper take streams
    /// through its own session instead (`canStream(id:for: .take)`).
    public static func canPreviewTake(id: String, language: String?) -> Bool {
        variant(id: id)?.engineID == .parakeet && ParakeetTranscriber.accepts(language: language, forModel: id)
    }

    /// The model a dictation take runs on: the picked one, or the recommended installed Whisper when the picked
    /// Parakeet can't speak `language`. With no Whisper installed the pick stays, and the session rejects the language.
    /// Auto (nil) is accepted: v3 transcribes whichever of its 25 languages it hears, v2 only English. A model that
    /// reads files only hands dictation to an installed Parakeet, then to the default model. A folder of the person's
    /// own that has gone gives way to the default model.
    public static func dictationModel(
        picked: String,
        language: String?,
        configuration: ManagedConfiguration = .shared,
        isInstalled: (String) -> Bool = { ModelStore.shared.isInstalled($0) }
    ) -> DictationModelChoice {
        // A managed default can be an added model whose folder has gone too.
        if hasGone(picked, isInstalled: isInstalled),
           case let standIn = liveDefault(configuration: configuration, isInstalled: isInstalled), standIn != picked {
            var choice = dictationModel(
                picked: standIn, language: language, configuration: configuration, isInstalled: isInstalled
            )
            choice.pickedWasGone = true
            return choice
        }
        if readsFilesOnly(id: picked) {
            let allowed = configuration.filterAllowed(all)
            let parakeet = automaticParakeet(language: language) { id in allowed.contains { $0.id == id } && isInstalled(id) }
            let model = parakeet ?? liveDefault(configuration: configuration, isInstalled: isInstalled)
            return DictationModelChoice(model: model, replacedParakeet: false)
        }
        guard variant(id: picked)?.engineID == .parakeet,
              !ParakeetTranscriber.accepts(language: language, forModel: picked)
        else { return DictationModelChoice(model: picked, replacedParakeet: false) }
        let whisper = configuration.filterAllowed(all).filter {
            $0.engineID == .whisperKit && isInstalled($0.id)
                && staticCapabilities(for: $0)?.supportedLanguages.allows(language ?? "") == true
        }
        guard let chosen = whisper.first(where: { $0.category == .recommended }) ?? whisper.first else {
            return DictationModelChoice(model: picked, replacedParakeet: false)
        }
        return DictationModelChoice(model: chosen.id, replacedParakeet: true)
    }

    /// The model live text runs on, for Live Captions and for a recording's live transcript. A picked model that is
    /// installed and can caption wins, and one that has gone falls back to Automatic. Automatic keeps the transcription
    /// model where only Whisper will do, then prefers Parakeet Ultra, v3, then v2 for English, which cost far less than
    /// Whisper. A transcription model that reads files only is never kept: the default model stands in for it.
    public static func liveTextModel(
        picked: String,
        transcriptionModel: String,
        language: String?,
        translatesToEnglish: Bool,
        preferredLanguage: String? = Locale.preferredLanguages.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier },
        configuration: ManagedConfiguration = .shared,
        isInstalled: (String) -> Bool = { ModelStore.shared.isInstalled($0) }
    ) -> LiveTextModelChoice {
        let allowed = configuration.filterAllowed(all + added)
        func usable(_ id: String) -> Bool {
            allowed.contains { $0.id == id } && isInstalled(id) && canStream(id: id, for: .captions)
        }
        let transcriptionModel = hasGone(transcriptionModel, isInstalled: isInstalled)
            ? liveDefault(configuration: configuration, isInstalled: isInstalled) : transcriptionModel
        var pickedWasGone = false
        if !picked.isEmpty {
            if usable(picked) { return LiveTextModelChoice(model: picked, pickedWasGone: false) }
            pickedWasGone = true
        }
        func automatic(_ id: String) -> LiveTextModelChoice { LiveTextModelChoice(model: id, pickedWasGone: pickedWasGone) }
        let filesOnly = readsFilesOnly(id: transcriptionModel)
        if !filesOnly, translatesToEnglish || variant(id: transcriptionModel)?.engineID != .whisperKit { return automatic(transcriptionModel) }
        if !translatesToEnglish, let parakeet = automaticParakeet(language: language, autoLanguage: preferredLanguage, usable: usable) {
            return automatic(parakeet)
        }
        return automatic(filesOnly ? liveDefault(configuration: configuration, isInstalled: isInstalled) : transcriptionModel)
    }

    /// A download of an id that isn't shipped would ask Hugging Face for a folder's name.
    private static func hasGone(_ id: String, isInstalled: (String) -> Bool) -> Bool {
        shippedVariant(id: id) == nil && !isInstalled(id)
    }

    /// The installed Parakeet an automatic choice prefers for `language`: Ultra, then v3, then v2 for a language named as English.
    static func automaticParakeet(language: String?, autoLanguage: String? = nil, usable: (String) -> Bool) -> String? {
        for id in [ultraID, parakeetV3ID] where usable(id) && ParakeetTranscriber.accepts(language: language ?? autoLanguage, forModel: id) {
            return id
        }
        if usable(parakeetV2ID), let language, ParakeetTranscriber.accepts(language: language, forModel: parakeetV2ID) { return parakeetV2ID }
        return nil
    }

    /// The default model, for live work a model that reads files only can't do; Apple Speech when the default is such a model.
    private static func liveDefault(configuration: ManagedConfiguration, isInstalled: (String) -> Bool) -> String {
        let id = defaultModelID(configuration: configuration, isInstalled: isInstalled)
        guard readsFilesOnly(id: id) else { return id }
        let hasAppleSpeech = appleSpeechRunsHere && variant(id: AppleSpeechTranscriber.syntheticModelID) != nil
        return hasAppleSpeech ? AppleSpeechTranscriber.syntheticModelID : fallbackModelID
    }

    /// Entries kept for people who already downloaded them, and on iPhone and iPad the models not yet tried on one;
    /// the pickers list them only when installed.
    #if os(iOS)
    public static let hiddenUnlessInstalled: Set<String> = [parakeetV2ID, ultraID, cohereID]
    #else
    public static let hiddenUnlessInstalled: Set<String> = [parakeetV2ID, parakeetV3ID]
    #endif

    /// With `memory`, a model the device lacks the memory for is left out too, until it is installed. A managed default is always listed.
    /// Apple Speech, which always counts as installed, is left out where the system can't run it.
    public static func isListed(
        _ id: String, installed: Bool, memory: UInt64? = ModelCatalog.deviceMemory, configuration: ManagedConfiguration = .shared,
        appleSpeechRuns: Bool = ModelCatalog.appleSpeechRunsHere
    ) -> Bool {
        if id == AppleSpeechTranscriber.syntheticModelID, !appleSpeechRuns { return false }
        if installed { return true }
        if hiddenUnlessInstalled.contains(id), configuration.defaultModel != id { return false }
        guard let memory, let variant = variant(id: id) else { return true }
        return variant.runs(withMemory: memory)
    }

    /// The shipped models a list offers, then the added ones `isInstalled` still finds.
    public static func listedVariants(
        configuration: ManagedConfiguration = .shared,
        isInstalled: (String) -> Bool = { ModelStore.shared.isInstalled($0) },
        memory: UInt64? = ModelCatalog.deviceMemory,
        added: [ModelVariant] = ModelCatalog.added
    ) -> [ModelVariant] {
        configuration.filterAllowed(all).filter {
            isListed($0.id, installed: isInstalled($0.id), memory: memory, configuration: configuration)
        }
            + configuration.filterAllowed(added).filter { isInstalled($0.id) }
    }

    /// The models `listedVariants` leaves out only because a Mac with `memory` bytes has too little for them.
    public static func hiddenForMemory(
        _ memory: UInt64,
        configuration: ManagedConfiguration = .shared,
        isInstalled: (String) -> Bool = { ModelStore.shared.isInstalled($0) }
    ) -> [ModelVariant] {
        configuration.filterAllowed(all).filter { variant in
            let installed = isInstalled(variant.id)
            return isListed(variant.id, installed: installed, memory: nil, configuration: configuration)
                && !isListed(variant.id, installed: installed, memory: memory, configuration: configuration)
        }
    }

    /// Best-effort suggestion for a mistyped or partial model id, e.g. the bare
    /// "parakeet-tdt-0.6b-v2" alias → "nvidia_parakeet-tdt-0.6b-v2". Nil when nothing is close,
    /// so ids for repos outside the catalog can still pass through untouched.
    public static func closestMatch(for id: String) -> ModelVariant? {
        let needle = id.lowercased()
        guard needle.count >= 4 else { return nil }
        let candidates = all.filter { $0.id.lowercased() != needle }
        if let suffix = candidates.first(where: { $0.id.lowercased().hasSuffix(needle) }) {
            return suffix
        }
        return candidates.first { $0.id.lowercased().contains(needle) }
    }

    public static func variants(for engineID: EngineID) -> [ModelVariant] {
        all.filter { $0.engineID == engineID }
    }

    /// A model that can handle `language`, to offer when the selected one can't. Prefers a
    /// drop-in on the same engine, an installed one first, then the recommended model, then anything that fits. Only models
    /// the lists offer too.
    public static func variantSupporting(
        language: String,
        preferring engineID: EngineID? = nil,
        configuration: ManagedConfiguration = .shared,
        isInstalled: (String) -> Bool = { ModelStore.shared.isInstalled($0) }
    ) -> ModelVariant? {
        let candidates = configuration.filterAllowed(all).filter {
            staticCapabilities(for: $0)?.supportedLanguages.allows(language) == true
                && isListed($0.id, installed: isInstalled($0.id), configuration: configuration)
        }
        return candidates.first { $0.engineID == engineID && $0.category == .recommended }
            ?? candidates.first { $0.engineID == engineID && isInstalled($0.id) }
            ?? candidates.first { $0.engineID == engineID }
            ?? candidates.first { $0.category == .recommended && isInstalled($0.id) }
            ?? candidates.first { $0.category == .recommended }
            ?? candidates.first
    }

    public static func effectiveCapabilities(
        for variant: ModelVariant,
        registry: EngineRegistry = .shared
    ) async -> EngineCapabilities? {
        guard let base = await registry.capabilities(for: variant.engineID) else { return nil }
        return base.tightened(by: variant.languageScope)
    }

    /// Synchronous capability lookup for UI gating. Returns nil for engines this build
    /// doesn't know about — callers must handle unknown engines explicitly rather than
    /// claim a possibly-wrong default. The registry remains the source of truth at run time.
    public static func staticCapabilities(for variant: ModelVariant) -> EngineCapabilities? {
        ParolaCoreBootstrap.builtInCapabilities[variant.engineID]?.tightened(by: variant.languageScope)
    }

    public static func staticCapabilities(forID id: String) -> EngineCapabilities? {
        variant(id: id).flatMap(staticCapabilities(for:))
    }

    /// The listed models that can dictate, in the picker's order; with a language named, only those that speak it.
    public static func dictationVariants(
        language: String?,
        configuration: ManagedConfiguration = .shared,
        isInstalled: (String) -> Bool = { ModelStore.shared.isInstalled($0) },
        memory: UInt64? = ModelCatalog.deviceMemory
    ) -> [ModelVariant] {
        groupedForPicker(configuration: configuration, isInstalled: isInstalled, memory: memory).flatMap(\.1).filter {
            canStream(id: $0.id, for: .dictation)
                && (language == nil || staticCapabilities(for: $0)?.supportedLanguages.allows(language) != false)
        }
    }

    /// Up to two models that can dictate in `language` when `model` doesn't know it, installed ones first; none when it does.
    public static func dictationVariants(
        insteadOf model: String,
        language: String,
        configuration: ManagedConfiguration = .shared,
        isInstalled: (String) -> Bool,
        memory: UInt64? = ModelCatalog.deviceMemory
    ) -> [ModelVariant] {
        guard staticCapabilities(forID: model)?.supportedLanguages.allows(language) == false else { return [] }
        let speaking = dictationVariants(language: language, configuration: configuration, isInstalled: isInstalled, memory: memory)
        return Array((speaking.filter { isInstalled($0.id) } + speaking.filter { !isInstalled($0.id) }).prefix(2))
    }

    public static func groupedForPicker(
        configuration: ManagedConfiguration = .shared,
        isInstalled: (String) -> Bool = { ModelStore.shared.isInstalled($0) },
        memory: UInt64? = ModelCatalog.deviceMemory,
        added: [ModelVariant] = ModelCatalog.added
    ) -> [(ModelCategory, [ModelVariant])] {
        let listed = listedVariants(configuration: configuration, isInstalled: isInstalled, memory: memory, added: added)
        let grouped = Dictionary(grouping: listed) { $0.category }
        return ModelCategory.allCases
            .compactMap { category in
                guard let variants = grouped[category], !variants.isEmpty else { return nil }
                let sorted = variants.sorted { a, b in
                    if category == .added { return a.displayName.localizedStandardCompare(b.displayName) == .orderedAscending }
                    if a.qualityTier != b.qualityTier { return a.qualityTier > b.qualityTier }
                    return a.sizeBytes < b.sizeBytes
                }
                return (category, sorted)
            }
    }
}

public struct LiveTextModelChoice: Equatable, Sendable {
    public let model: String
    /// The picked model was no longer installed or allowed, so Automatic chose.
    public let pickedWasGone: Bool
}

public struct DictationModelChoice: Equatable, Sendable {
    public let model: String
    public let replacedParakeet: Bool
    /// The picked model's folder was no longer there, so the default model stands in.
    public var pickedWasGone = false
}

extension ModelCatalog {
    /// What the recommended Whisper needs to work beside a person's other apps: it held over 4 GB while a batch ran.
    static let roomyMemoryBytes: UInt64 = 12 << 30

    /// The one model to suggest: the recommended Whisper, or on a Mac with little memory the light Parakeet when it speaks all of `languages`.
    public static func suggestion(among variants: [ModelVariant] = all, memory: UInt64, languages: [String]) -> ModelVariant? {
        let whisper = variants.first { $0.category == .recommended && $0.engineID != .appleSpeech }
        guard memory < roomyMemoryBytes, let light = variants.first(where: { $0.id == ultraID && isListed($0.id, installed: false) }),
              languages.allSatisfy({ staticCapabilities(for: light)?.supportedLanguages.allows($0) == true })
        else { return whisper }
        return light
    }
}
