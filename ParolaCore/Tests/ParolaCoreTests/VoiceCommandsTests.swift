import Foundation
import Testing
@testable import ParolaCore
@testable import ParolaDictation

@Suite("Voice commands")
struct VoiceCommandsTests {
    @Test(
        "applies command",
        arguments: [
            (name: "english period", input: "hello period", language: "en", expected: "hello."),
            (name: "english comma", input: "hello comma world", language: "en", expected: "hello, world"),
            (name: "english question mark", input: "how are you question mark", language: "en", expected: "how are you?"),
            (name: "english new line", input: "first paragraph new line second paragraph", language: "en", expected: "first paragraph\nsecond paragraph"),
            (name: "english new paragraph", input: "end new paragraph start", language: "en", expected: "end\n\nstart"),
            (name: "uppercase command", input: "hello PERIOD", language: "en", expected: "hello."),
            (name: "mixed case command", input: "hello Comma world", language: "en", expected: "hello, world"),
            (name: "non-command text preserved", input: "plain text with no commands", language: "en", expected: "plain text with no commands"),
            (name: "multiple commands collapse whitespace", input: "a comma b period", language: "en", expected: "a, b."),
            (name: "regional code matches", input: "hello period", language: "en-US", expected: "hello."),
            (name: "italian punto", input: "ciao punto come stai", language: "it", expected: "ciao. come stai"),
            (name: "italian virgola", input: "ciao virgola amico", language: "it", expected: "ciao, amico"),
            (name: "italian a capo", input: "primo a capo secondo", language: "it", expected: "primo\nsecondo"),
            (name: "italian punto e virgola multi-word", input: "uno punto e virgola due", language: "it", expected: "uno; due"),
        ]
    )
    func applyTo(name: String, input: String, language: String, expected: String) {
        #expect(VoiceCommands.applyTo(input, language: language) == expected)
    }

    @Test(
        "commands from another language never fire",
        arguments: [
            (name: "italian noun survives english dictation", input: "il punto \u{00E8} questo", language: "en" as String?, expected: "il punto \u{00E8} questo"),
            (name: "english noun survives italian dictation", input: "use a comma here", language: "it" as String?, expected: "use a comma here"),
            (name: "auto-detect applies none", input: "hello period", language: nil as String?, expected: "hello period"),
            (name: "unsupported language applies none", input: "hallo period punkt", language: "pt" as String?, expected: "hallo period punkt"),
            (name: "spanish words survive french dictation", input: "un punto y coma", language: "fr" as String?, expected: "un punto y coma"),
        ]
    )
    func languageGate(name: String, input: String, language: String?, expected: String) {
        #expect(VoiceCommands.applyTo(input, language: language) == expected)
    }

    @Test(
        "spanish commands",
        arguments: [
            (input: "hola punto qué tal", expected: "hola. qué tal"),
            (input: "hola coma amigo", expected: "hola, amigo"),
            (input: "cómo estás signo de interrogación", expected: "cómo estás?"),
            (input: "qué bien signo de exclamación", expected: "qué bien!"),
            (input: "uno punto y coma dos", expected: "uno; dos"),
            (input: "esto dos puntos aquello", expected: "esto: aquello"),
            (input: "primero nueva línea segundo", expected: "primero\nsegundo"),
            (input: "fin nuevo párrafo inicio", expected: "fin\n\ninicio"),
            (input: "primero nueva linea segundo", expected: "primero\nsegundo"),
        ]
    )
    func spanish(input: String, expected: String) {
        #expect(VoiceCommands.applyTo(input, language: "es-ES") == expected)
    }

    @Test(
        "french commands",
        arguments: [
            (input: "bonjour point ça va", expected: "bonjour. ça va"),
            (input: "bonjour virgule ami", expected: "bonjour, ami"),
            (input: "ça va point d'interrogation", expected: "ça va?"),
            (input: "ça va point d\u{2019}interrogation", expected: "ça va?"),
            (input: "super point d'exclamation", expected: "super!"),
            (input: "un point virgule deux", expected: "un; deux"),
            (input: "un point-virgule deux", expected: "un; deux"),
            (input: "ceci deux points cela", expected: "ceci: cela"),
            (input: "premier à la ligne second", expected: "premier\nsecond"),
            (input: "premier nouvelle ligne second", expected: "premier\nsecond"),
            (input: "fin nouveau paragraphe début", expected: "fin\n\ndébut"),
        ]
    )
    func french(input: String, expected: String) {
        #expect(VoiceCommands.applyTo(input, language: "fr") == expected)
    }

    @Test(
        "german commands",
        arguments: [
            (input: "hallo Punkt wie geht's", expected: "hallo. wie geht's"),
            (input: "hallo punkt", expected: "hallo."),
            (input: "hallo Komma Freund", expected: "hallo, Freund"),
            (input: "wie geht's Fragezeichen", expected: "wie geht's?"),
            (input: "toll Ausrufezeichen", expected: "toll!"),
            (input: "eins Semikolon zwei", expected: "eins; zwei"),
            (input: "dies Doppelpunkt das", expected: "dies: das"),
            (input: "erste neue Zeile zweite", expected: "erste\nzweite"),
            (input: "Ende neuer Absatz Anfang", expected: "Ende\n\nAnfang"),
        ]
    )
    func german(input: String, expected: String) {
        #expect(VoiceCommands.applyTo(input, language: "de-DE") == expected)
    }
}
