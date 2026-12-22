import Foundation
import Testing
import FluidAudio
import ParolaCore
import ParolaSpeech
import ParolaTestSupport

@Suite("VoiceCatalog")
struct VoiceCatalogTests {
    @Test("pack ids are unique, and each pack's voices are unique per language and carry its pack id")
    func uniqueIDs() {
        let packIDs = VoiceCatalog.packs.map(\.id)
        let duplicateVoices = VoiceCatalog.packs.flatMap { pack in
            pack.voicesByLanguage
                .filter { _, voices in Set(voices.map(\.id)).count != voices.count }
                .map { language, _ in "\(pack.id) \(language)" }
        }
        let foreignVoices = VoiceCatalog.packs.flatMap { pack in
            pack.voicesByLanguage.values.joined()
                .filter { voice in
                    guard case .neural(let owner, _) = voice.id.kind else { return true }
                    return owner != pack.id
                }
                .map(\.id.rawValue)
        }
        #expect(Set(packIDs).count == packIDs.count)
        #expect(duplicateVoices.isEmpty, Comment(rawValue: duplicateVoices.joined(separator: ", ")))
        #expect(foreignVoices.isEmpty, Comment(rawValue: foreignVoices.joined(separator: ", ")))
    }

    @Test("the Apple system pack is listed, owns nothing on disk, and finds its voices at run time")
    func applePack() throws {
        let listed = VoiceCatalog.packs.first { $0.id == "apple" }
        let apple = try #require(listed)
        #expect(apple == VoiceCatalog.apple)
        #expect(apple.engine == .apple)
        #expect(apple.sizeBytes == 0)
        #expect(apple.parts.isEmpty)
        #expect(apple.voicesByLanguage.isEmpty)
        #expect(apple.supersededInstallDirectories.isEmpty)
        #expect(apple.licence == nil)
    }

    @Test("every offered language has exactly one default voice")
    func oneDefaultPerLanguage() {
        let offenders = VoiceCatalog.packs.flatMap { pack in
            pack.voicesByLanguage
                .filter { _, voices in voices.filter(\.isDefault).count != 1 }
                .map { language, _ in "\(pack.id) \(language)" }
        }
        #expect(offenders.isEmpty, Comment(rawValue: offenders.joined(separator: ", ")))
    }

    private var neuralPacks: [VoicePack] { VoiceCatalog.packs.filter { !$0.parts.isEmpty } }

    @Test("every neural part has a 40-hex pin, an include list and a size")
    func pinsAndIncludeLists() {
        let hex = Set("0123456789abcdef")
        for pack in neuralPacks {
            #expect(pack.sizeBytes == pack.parts.map(\.sizeBytes).reduce(0, +), Comment(rawValue: pack.id))
            for part in pack.parts {
                #expect(part.revision.count == 40 && part.revision.allSatisfy(hex.contains), Comment(rawValue: pack.id))
                #expect(!part.include.isEmpty && part.sizeBytes > 0, Comment(rawValue: pack.id))
            }
        }
    }

    @Test("the recommended table points at voices their packs offer, never Qwen or Apple, for every neural language")
    func recommendedResolves() {
        let offered = Set(neuralPacks.flatMap { $0.voicesByLanguage.keys })
        #expect(Set(VoiceCatalog.recommended.keys) == offered)
        for (language, voice) in VoiceCatalog.recommended {
            let pack = VoiceCatalog.pack(for: voice)
            #expect(pack != nil && pack?.engine != .qwen && pack?.engine != .apple, Comment(rawValue: language))
            #expect(pack?.voicesByLanguage[language]?.contains { $0.id == voice } == true, Comment(rawValue: language))
        }
        #expect(VoiceCatalog.recommended["it"]?.rawValue == "pocket-tts-italian/giovanni")
        #expect(VoiceCatalog.recommended["en"]?.rawValue == "supertonic-3/F1")
    }

    @Test("install folders are disjoint from each other and from every model ModelCatalog installs")
    func installFoldersDisjoint() {
        let store = ModelStore(
            modelsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString)"),
            defaults: temporaryDefaults()
        )
        let voices = VoiceStore(modelStore: store, isLicenceAcknowledged: { _ in true })
        let folders = neuralPacks.flatMap(\.parts).map { voices.installURL(of: $0).standardizedFileURL.path }
        let models = ModelCatalog.all.map { store.installedURL(for: $0.downloadSource).standardizedFileURL.path }
        let all = folders + models
        for (index, path) in all.enumerated() {
            for other in all[(index + 1)...] {
                #expect(!(path == other || path.hasPrefix(other + "/") || other.hasPrefix(path + "/")), Comment(rawValue: path))
            }
        }
        #expect(!VoiceCatalog.packs.map(\.id).contains { id in ModelCatalog.all.contains { $0.id == id } })
    }

    @Test("Supertonic's include list covers what FluidAudio loads and every voice style, and its folder is where FluidAudio looks")
    func supertonicIncludeList() throws {
        let part = try #require(VoiceCatalog.supertonic.parts.first)
        func covered(_ file: String) -> Bool {
            part.include.contains { $0.hasSuffix("/") ? file.hasPrefix($0) || $0 == file + "/" : $0 == file }
        }
        let required = ModelNames.Supertonic3.requiredFiles(veVariant: "ane-int4")
        #expect(required.allSatisfy(covered), Comment(rawValue: "\(required.filter { !covered($0) })"))
        #expect(Supertonic3Voice.allCases.allSatisfy { covered($0.fileName) })
        #expect(part.installDirectory == "FluidInference/\(Repo.supertonic3.folderName)")
        #expect(part.include.allSatisfy { !$0.contains("mlpackage") })
    }

    @Test("a Pocket pack lands where FluidAudio's downloader would look, and holds what the int8 reader needs")
    func pocketLayout() throws {
        let languages: [(String, PocketTtsLanguage)] = [
            ("pocket-tts-italian", .italian), ("pocket-tts-english", .english2026Apr), ("pocket-tts-spanish", .spanish),
            ("pocket-tts-german", .german), ("pocket-tts-portuguese", .portuguese), ("pocket-tts-french", .french24L),
        ]
        #expect(VoiceCatalog.pocketPacks.map(\.id) == languages.map(\.0))
        for (id, language) in languages {
            let pack = try #require(VoiceCatalog.pack(id: id))
            let part = try #require(pack.parts.first)
            #expect(part.installDirectory == "FluidInference/\(id)")
            #expect(
                part.contentSubdirectory
                    == "\(PocketTtsConstants.defaultModelsSubdirectory)/\(Repo.pocketTts.folderName)"
            )
            let required = ModelNames.PocketTTS.requiredModels(precision: .int8, placement: .gpu)
                .subtracting([ModelNames.PocketTTS.constantsBinDir])
            for name in required {
                #expect(part.include.contains("\(language.repoSubdirectory)/\(name)/"), Comment(rawValue: "\(id) \(name)"))
            }
            for voice in pack.voicesByLanguage.values.joined() {
                guard case .neural(_, let name) = voice.id.kind else { continue }
                #expect(part.include.contains("\(language.repoSubdirectory)/constants_bin/\(name).safetensors"))
            }
            #expect(part.include.allSatisfy { $0.hasPrefix(language.repoSubdirectory + "/") })
            #expect(pack.licence?.attribution == "Pocket TTS by Kyutai, CC BY 4.0, Core ML conversion by FluidInference")
        }
    }

    @Test("Supertonic offers FluidAudio's languages that Whisper also transcribes, with F1 as the default and M1 beside it")
    func supertonicLanguages() {
        let fluid = Set(Supertonic3Constants.availableLanguages).subtracting(["na"])
        let expected = fluid.intersection(WhisperLanguages.codes)
        #expect(Set(VoiceCatalog.supertonicLanguages) == expected)
        #expect(Set(VoiceCatalog.supertonic.voicesByLanguage.keys) == expected)
        for voices in VoiceCatalog.supertonic.voicesByLanguage.values {
            #expect(voices.map(\.id.rawValue) == ["supertonic-3/F1", "supertonic-3/M1"])
            #expect(voices.first?.isDefault == true)
        }
    }

    @Test("Supertonic needs its licence accepted and says its voices are computer-generated; Pocket needs a credit line only")
    func licences() {
        #expect(VoiceCatalog.supertonic.licence?.requiresAcknowledgement == true)
        #expect(VoiceCatalog.supertonic.licence?.requiresSyntheticSpeechDisclosure == true)
        #expect(VoiceCatalog.pocketPacks.allSatisfy { $0.licence?.requiresAcknowledgement == false })
    }
}

@Suite("Voice readiness and previews")
struct VoiceReadinessTests {
    @Test("Supertonic and the six Pocket packs are readable; only 24-layer French has a speed limit")
    func readablePacks() {
        #expect(VoiceCatalog.readablePacks.map(\.id) == [
            "supertonic-3", "pocket-tts-italian", "pocket-tts-english", "pocket-tts-spanish", "pocket-tts-german", "pocket-tts-portuguese",
            "pocket-tts-french",
        ])
        #expect(!VoiceCatalog.apple.hasRenderer)
        #expect(VoiceCatalog.pocketPacks.map(\.maxRealTimeFactor) == [nil, nil, nil, nil, nil, 0.9])
    }

    @Test("every Supertonic voice and preview language has a bundled clip, within the size budget")
    func clipsExist() throws {
        let pack = VoiceCatalog.supertonic
        let names = VoicePreviews.clipNames(for: pack)
        #expect(names.count == 12)
        var total = 0
        for language in VoicePreviews.languages {
            for option in try #require(pack.voicesByLanguage[language]) {
                let clip = try #require(VoicePreviews.clip(for: option.id, language: language))
                #expect(clip.language == language)
                #expect(!clip.isEnglishFallback)
                total += (try FileManager.default.attributesOfItem(atPath: clip.url.path)[.size] as? Int) ?? 0
            }
        }
        #expect(total > 0 && total <= 3_000_000)
    }

    @Test("a language without its own clip plays the English one of the same voice, marked as such")
    func englishFallback() throws {
        let m1 = try #require(VoiceID.neural(pack: "supertonic-3", voice: "M1"))
        let clip = try #require(VoicePreviews.clip(for: m1, language: "ko-KR"))
        #expect(clip.isEnglishFallback)
        #expect(clip.language == "en")
        #expect(clip.url.lastPathComponent == "supertonic-M1-en.m4a")
    }

    @Test("a Pocket voice has a clip only in its own language, and none when its recording has no stated licence")
    func pocketClips() throws {
        var total = 0
        var unlicensed = 0
        for pack in VoiceCatalog.pocketPacks {
            for (language, options) in pack.voicesByLanguage {
                for option in options {
                    if case .neural(_, let voice) = option.id.kind, VoicePreviews.voicesWithoutClip.contains(voice) {
                        #expect(VoicePreviews.clip(for: option.id, language: language) == nil)
                        unlicensed += 1
                        continue
                    }
                    let clip = try #require(VoicePreviews.clip(for: option.id, language: language), Comment(rawValue: option.id.rawValue))
                    #expect(clip.language == language && !clip.isEnglishFallback)
                    total += (try FileManager.default.attributesOfItem(atPath: clip.url.path)[.size] as? Int) ?? 0
                }
            }
        }
        #expect(unlicensed == 2)
        #expect(total > 0 && total <= 1_000_000)
        let giovanni = try #require(VoiceID.neural(pack: "pocket-tts-italian", voice: "giovanni"))
        #expect(VoicePreviews.clip(for: giovanni, language: "ko") == nil)
    }

    @Test("Apple voices have no clip")
    func noClip() {
        #expect(VoicePreviews.clip(for: .appleAutomatic, language: "en") == nil)
    }

    @Test("the clip sentences carry no digits")
    func digitFree() {
        #expect(VoicePreviews.languages.allSatisfy { VoicePreviews.sentences[$0]?.contains(where: \.isNumber) == false })
    }
}
