import Foundation
import ParolaCore
import ParolaSpeech
import Testing
@testable import Parola

private func voice(
    _ id: String, _ name: String, _ language: String, _ quality: VoiceDescriptor.Quality = .default, personal: Bool = false
) -> VoiceDescriptor {
    VoiceDescriptor(
        identifier: id, name: name, language: language, quality: quality, isNovelty: false, isPersonal: personal,
        family: .standard
    )
}

private let italian = VoiceID.apple(identifier: "com.test.it.federica")!

@Suite("Read Aloud voices")
struct ReadAloudVoicesTests {
    @Test("the chooser trigger is a function of the saved choice, the neural offers and the Apple voices")
    func triggerTable() {
        typealias Row = (saved: VoiceID?, usable: Bool, neural: Bool, apple: Bool, expected: ReadAloudVoiceDecision)
        let rows: [Row] = [
            (nil, false, false, true, .read(.appleAutomatic)),
            (italian, true, false, true, .read(italian)),
            (italian, true, true, true, .read(italian)),
            (.appleAutomatic, true, true, true, .read(.appleAutomatic)),
            (nil, false, true, true, .chooser),
            (nil, false, true, false, .chooser),
            (italian, false, false, true, .chooser),
            (italian, false, true, true, .chooser),
            (nil, false, false, false, .noVoice),
            (italian, false, false, false, .noVoice),
        ]
        for row in rows {
            let decision = ReadAloudVoices.decide(
                saved: row.saved, savedIsUsable: row.usable, neuralOffers: row.neural, appleVoices: row.apple
            )
            #expect(decision == row.expected, "saved \(String(describing: row.saved)) usable \(row.usable) neural \(row.neural) apple \(row.apple)")
        }
    }

    @Test("every pack with a renderer offers its languages, installed or not, the Recommended pack first")
    func neuralOffersListPacksWithRenderers() {
        #expect(ReadAloudVoices.neuralOffers(for: "it-IT", installed: []).map(\.id.rawValue) == ["pocket-tts-italian/giovanni", "supertonic-3/F1", "supertonic-3/M1"])
        #expect(ReadAloudVoices.neuralOffers(for: "en", installed: []).map(\.id.rawValue) == ["supertonic-3/F1", "supertonic-3/M1", "pocket-tts-english/alba", "pocket-tts-english/michael"])
        #expect(ReadAloudVoices.neuralOffers(for: "fr", installed: []).map(\.id.rawValue) == ["supertonic-3/F1", "supertonic-3/M1", "pocket-tts-french/estelle"])
        #expect(ReadAloudVoices.neuralOffers(for: "yue", installed: []).isEmpty)
    }

    @Test("a managed Mac offers only the packs it already has")
    func managedMacOffersInstalledOnly() {
        #expect(ReadAloudVoices.neuralOffers(for: "it", installed: [], downloadsAllowed: false).isEmpty)
        #expect(ReadAloudVoices.neuralOffers(for: "it", installed: ["supertonic-3"], downloadsAllowed: false).count == 2)
    }

    @Test("a language's pending voice keeps reading on Apple, or on the chooser when the Mac has no Apple voice")
    func pendingDecision() {
        let giovanni = VoiceID.neural(pack: "supertonic-3", voice: "F1")!
        #expect(ReadAloudVoices.decide(saved: nil, savedIsUsable: false, neuralOffers: true, appleVoices: true, pending: true) == .read(.appleAutomatic))
        #expect(ReadAloudVoices.decide(saved: nil, savedIsUsable: false, neuralOffers: true, appleVoices: false, pending: true) == .chooser)
        #expect(ReadAloudVoices.decide(saved: giovanni, savedIsUsable: true, neuralOffers: true, appleVoices: true, pending: true) == .read(giovanni))
    }

    @Test("a saved voice counts only when it is installed for that language and not marked unusable")
    func usability() {
        let inventory = AppleVoiceInventory(
            voices: [voice("a.it", "Federica", "it-IT", .premium), voice("a.en", "Ava", "en-US"), voice("a.hk", "Sinji", "zh-HK")],
            unusable: ["a.bad"]
        )
        #expect(ReadAloudVoices.isUsable(.appleAutomatic, for: "it", in: inventory))
        #expect(ReadAloudVoices.isUsable(.apple(identifier: "a.it")!, for: "it-IT", in: inventory))
        #expect(!ReadAloudVoices.isUsable(.apple(identifier: "a.en")!, for: "it", in: inventory))
        #expect(!ReadAloudVoices.isUsable(.apple(identifier: "gone")!, for: "it", in: inventory))
        #expect(!ReadAloudVoices.isUsable(.appleAutomatic, for: "fa", in: inventory))
        #expect(ReadAloudVoices.isUsable(.apple(identifier: "a.hk")!, for: "yue", in: inventory))
        #expect(!ReadAloudVoices.isUsable(.neural(pack: "pocket-tts-italian", voice: "giovanni")!, for: "it", in: inventory))

        let marked = AppleVoiceInventory(voices: inventory.voices, unusable: ["a.it"])
        #expect(!ReadAloudVoices.isUsable(.apple(identifier: "a.it")!, for: "it", in: marked))
        #expect(!ReadAloudVoices.isUsable(.appleAutomatic, for: "it", in: marked))
    }

    @Test("the pop-up starts with Automatic, then ranked voices, then the ones that can't read")
    func menuEntries() {
        let inventory = AppleVoiceInventory(
            voices: [
                voice("a.compact", "Alice", "it-IT"),
                voice("a.premium", "Federica", "it-IT", .premium),
                voice("a.enhanced", "Emma", "it-IT", .enhanced),
                voice("a.bad", "Cosimo", "it-IT", .premium),
                voice("a.en", "Ava", "en-US"),
            ],
            unusable: ["a.bad"]
        )
        let entries = ReadAloudVoices.menuEntries(for: "it", in: inventory)
        #expect(entries.map(\.voice.rawValue) == [
            "apple:auto", "apple:a.premium", "apple:a.enhanced", "apple:a.compact", "apple:a.bad",
        ])
        #expect(entries.map(\.isUsable) == [true, true, true, true, false])
        #expect(entries[0].title == "Automatic (best installed)")
        #expect(entries[1].title == "Federica · Premium")
        #expect(entries[2].title == "Emma · Enhanced")
        #expect(entries[3].title == "Alice")
        #expect(entries[4].title == "Cosimo · Can't read aloud with this voice.")
    }

    @Test("a language with no Apple voice has no Built-in entries")
    func noAppleVoice() {
        let inventory = AppleVoiceInventory(voices: [voice("a.en", "Ava", "en-US")], unusable: [])
        #expect(ReadAloudVoices.menuEntries(for: "fa", in: inventory).isEmpty)
        #expect(!ReadAloudVoices.hasAppleVoice(for: "fa", in: inventory))
        let allBad = AppleVoiceInventory(voices: [voice("a.en", "Ava", "en-US")], unusable: ["a.en"])
        #expect(ReadAloudVoices.menuEntries(for: "en", in: allBad).isEmpty)
    }

    @Test("Personal Voice shows in the pop-up under its own badge")
    func personalVoiceEntry() {
        let inventory = AppleVoiceInventory(
            voices: [voice("a.mine", "My Voice", "it-IT", .default, personal: true), voice("a.it", "Alice", "it-IT")],
            unusable: []
        )
        let titles = ReadAloudVoices.menuEntries(for: "it", in: inventory).map(\.title)
        #expect(titles == ["Automatic (best installed)", "My Voice · Personal Voice", "Alice"])
    }

    @Test("the Settings rows join the library, the saved choices, the interface and the translation targets")
    func languageRows() {
        let rows = ReadAloudVoices.rows(
            known: ["IT", "en", "unknown"], saved: ["fr", "en"], interface: "it-IT", translations: ["de", "EN-GB", ""]
        )
        #expect(Set(rows) == ["it", "en", "fr", "de"])
        #expect(rows.count == 4)
    }

    @Test("the Personal Voice section follows the authorisation status")
    func personalVoiceRule() {
        #expect(ReadAloudVoices.personalVoice(status: .unsupported, personalVoices: 0) == .hidden)
        #expect(ReadAloudVoices.personalVoice(status: .notDetermined, personalVoices: 0) == .askButton)
        #expect(ReadAloudVoices.personalVoice(status: .denied, personalVoices: 0) == .deniedNote)
        #expect(ReadAloudVoices.personalVoice(status: .authorized, personalVoices: 2) == .granted(voices: 2))
    }

    @Test("Get more voices tries the speech anchor, then spoken content, then the bare pane")
    func moreVoicesOrder() {
        let urls = ReadAloudVoices.systemSettingsURLs.map(\.absoluteString)
        #expect(urls == [
            "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?AX_SPEECH_VOICES",
            "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?AX_FEATURE_SPOKENCONTENT",
            "x-apple.systempreferences:com.apple.Accessibility-Settings.extension",
        ])
    }

    @Test("saved voices round-trip as JSON keyed by base language, and bad entries are dropped")
    func savedCodec() throws {
        let saved: [String: VoiceID] = ["it": italian, "en": .appleAutomatic]
        let json = try #require(ReadAloudVoices.encodeSaved(saved))
        #expect(json == #"{"en":"apple:auto","it":"apple:com.test.it.federica"}"#)
        #expect(ReadAloudVoices.decodeSaved(json) == saved)
        #expect(ReadAloudVoices.decodeSaved(#"{"en-GB":"apple:auto","fr":"nonsense","yue":"apple:x"}"#)
            == ["en": .appleAutomatic, "yue": VoiceID.apple(identifier: "x")!])
        #expect(ReadAloudVoices.decodeSaved("not json").isEmpty)
        #expect(ReadAloudVoices.decodeSaved(nil).isEmpty)
        #expect(ReadAloudVoices.encodeSaved([:]) == nil)
    }

    @Test("the keys follow the base language and keep yue apart from zh")
    func keys() {
        #expect(ReadAloudVoices.key(for: "en-GB") == "en")
        #expect(ReadAloudVoices.key(for: "zh-Hant") == "zh")
        #expect(ReadAloudVoices.key(for: "yue") == "yue")
    }

    @Test("the sample sentence is fixed per language, free of digits, and English when a language has none")
    func sampleSentence() {
        for (language, text) in ReadAloudVoices.sampleSentences {
            #expect(!text.contains { $0.isNumber }, "digits in the \(language) sample")
        }
        #expect(ReadAloudVoices.sampleSentence(for: "it-IT") == "Così leggerò la tua trascrizione.")
        #expect(ReadAloudVoices.sampleSentence(for: "fa") == ReadAloudVoices.sampleSentence(for: "en"))
    }

    @Test("the failure line names the voice, and names the best installed one for Automatic")
    func failureLine() {
        let inventory = AppleVoiceInventory(
            voices: [voice("a.it", "Federica", "it-IT", .premium), voice("a.alice", "Alice", "it-IT")], unusable: []
        )
        #expect(ReadAloudVoices.spokenName(of: .appleAutomatic, language: "it", in: inventory) == "Federica")
        #expect(ReadAloudVoices.spokenName(of: .apple(identifier: "a.alice")!, language: "it", in: inventory) == "Alice")
        #expect(ReadAloudVoices.spokenName(of: .appleAutomatic, language: "fa", in: inventory) == "the built-in voice")
    }

    @Test("the new strings read in English and Italian")
    func italianStrings() throws {
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        let italian = try #require(Bundle(path: path))
        let keys: [(String, String)] = [
            ("Choose a voice to read %@", "Scegli una voce per leggere in %@"),
            ("No voice on this Mac reads %@.", "Nessuna voce su questo Mac legge in %@."),
            ("ReadAloud.Card.BuiltIn", "Integrata"),
            ("ReadAloud.Card.BuiltIn.Detail", "Integrata in macOS. Pronta subito."),
            ("ReadAloud.Card.Recommended", "Consigliata"),
            ("Settings.Route.ReadAloud", "Lettura ad alta voce"),
            ("This voice can't keep up at this speed.", "A questa velocità la voce non riesce a stare al passo."),
            ("Too fast for this voice", "Troppo veloce per questa voce"),
            ("Use the built-in voice for now", "Usa la voce integrata per ora"),
            ("Couldn't continue with %@.", "Impossibile continuare con %@."),
            ("Choose Voice…", "Scegli la voce…"),
            ("Get More Voices…", "Scarica altre voci…"),
            ("Automatic (best installed)", "Automatica (la migliore installata)"),
            ("Read Aloud", "Leggi ad alta voce"),
            ("The voice Parola reads with, one for each language.", "La voce con cui Parola legge, una per ogni lingua."),
        ]
        for (key, expected) in keys {
            #expect(italian.localizedString(forKey: key, value: "MISSING", table: nil) == expected, "Italian for \(key)")
        }
    }

    @Test("Italian's badge is on Giovanni's pack, and moves to the first readable pack if Pocket has none")
    func recommendedFallsBack() {
        let pocket = VoiceCatalog.pocketPacks[0]
        #expect(ReadAloudVoices.isRecommended(pocket, for: "it"))
        #expect(!ReadAloudVoices.isRecommended(VoiceCatalog.supertonic, for: "it"))
        #expect(ReadAloudVoices.isRecommended(VoiceCatalog.supertonic, for: "it", readable: [VoiceCatalog.supertonic]))
        #expect(!ReadAloudVoices.isRecommended(pocket, for: "it", readable: [VoiceCatalog.supertonic]))
        #expect(ReadAloudVoices.isRecommended(VoiceCatalog.supertonic, for: "en"))
        #expect(!ReadAloudVoices.isRecommended(VoiceCatalog.pocketPacks[1], for: "en"))
    }

    @Test("Supertonic's styles read Female 1 to Male 5 everywhere, and a named voice keeps its name")
    func supertonicNames() throws {
        let f1 = try #require(VoiceCatalog.supertonic.voicesByLanguage["en"]?.first { $0.isDefault })
        let m1 = try #require(VoiceCatalog.supertonic.voicesByLanguage["en"]?.first { !$0.isDefault })
        #expect(ReadAloudVoices.voiceTitle(f1) == "Female 1")
        #expect(ReadAloudVoices.voiceTitle(m1) == "Male 1")
        #expect(ReadAloudVoices.displayName(of: f1.id, language: "en", in: AppleVoiceInventory()) == "Female 1")
        let giovanni = try #require(VoiceCatalog.pocketPacks[0].voicesByLanguage["it"]?.first)
        #expect(ReadAloudVoices.voiceTitle(giovanni) == "Giovanni · male")
    }
}
