import Testing
@testable import ParolaCore

@Suite("Messages that ask nothing")
struct SmallTalkTests {
    @Test("a greeting, a thank-you and the question what Parola can do are told apart", arguments: [
        ("Hello", SmallTalk.greeting), ("hi Parola!", .greeting), ("Ciao", .greeting), ("Buongiorno a tutti", .greeting), ("¡Hola! Buenos días", .greeting),
        ("Bonjour", .greeting), ("Grüß Gott", .greeting), ("Guten Morgen", .greeting),
        ("How are you?", .greeting), ("Hello, nice to meet you", .greeting), ("Ciao, come va?", .greeting), ("Wie geht's?", .greeting), ("Ça va ?", .greeting),
        ("ok, thank you so much", .thanks), ("Grazie mille", .thanks), ("Danke schön", .thanks), ("Hi, thanks!", .thanks),
        ("Hello, what can you do?", .help), ("Cosa puoi fare?", .help), ("Was kannst du?", .help), ("¿Qué puedes hacer?", .help), ("Comment ça marche ?", .help),
    ])
    func told(message: String, kind: SmallTalk) {
        #expect(SmallTalk(message) == kind)
    }

    @Test("a question stays a question, whatever it opens with", arguments: [
        "", "?", "ok", "Parola", "Hello world", "Hi, what did Marta say about the budget?", "Ciao, cosa ha detto Marco?", "What did Grazia decide?",
        "hash of hello", "Who said thank you?", "Danke an wen?", "How does this work with AES?", "How are you supposed to clean the lens?", "Come va il progetto?", "什么时候开会",
    ])
    func question(message: String) {
        #expect(SmallTalk(message) == nil)
    }
}
