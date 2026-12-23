import Foundation

/// A message that asks nothing about the recordings. Told by its words alone, in the app's five languages: every one of them has to
/// belong to a greeting, a thank-you or "what can you do", so a question that merely opens with "Hello" is still a question.
public enum SmallTalk: Sendable, Hashable {
    case greeting
    case thanks
    /// It asks what Parola can do.
    case help

    public init?(_ message: String) {
        let words = message.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacing("ß", with: "ss").split { !$0.isLetter }.map(String.init)
        guard !words.isEmpty, words.count <= 12 else { return nil }
        var found: Set<SmallTalk> = []
        var rest = words[...]
        while let first = rest.first {
            let phrase = Self.phrases.first { rest.starts(with: $0.words) }
            if let phrase {
                found.insert(phrase.kind)
                rest = rest.dropFirst(phrase.words.count)
            } else if Self.fillers.contains(first) {
                rest = rest.dropFirst()
            } else {
                return nil
            }
        }
        guard let kind = [SmallTalk.help, .thanks, .greeting].first(where: found.contains) else { return nil }
        self = kind
    }

    private static let fillers: Set<String> = ["parola", "there", "ok", "okay", "so", "much", "a", "tutti", "todos", "tous", "zusammen"]

    /// The longest first, so "thank you very much" isn't read as "thank you" and two words left over.
    private static let phrases: [(words: [String], kind: SmallTalk)] = lists.flatMap { kind, list in
        list.split(separator: ",").map { (words: $0.split(separator: " ").map(String.init), kind: kind) }
    }.sorted { $0.words.count > $1.words.count }

    private static let lists: [(SmallTalk, String)] = [
        (.greeting, """
            hello, hi, hey, good morning, good afternoon, good evening, ciao, salve, buongiorno, buon giorno, buonasera, buona sera, \
            buon pomeriggio, hola, buenos dias, buenas tardes, buenas noches, buenas, bonjour, bonsoir, salut, coucou, hallo, moin, servus, \
            guten morgen, guten tag, guten abend, gruss gott, how are you, how are you doing, how is it going, how s it going, nice to meet you, \
            come stai, come va, piacere, piacere di conoscerti, que tal, como estas, mucho gusto, encantado, encantada, ca va, comment ca va, \
            comment allez vous, enchante, enchantee, wie geht s, wie geht es dir, freut mich
            """),
        (.thanks, """
            thanks, thank you, thank you very much, many thanks, grazie, grazie mille, mille grazie, molte grazie, gracias, muchas gracias, \
            merci, merci beaucoup, danke, danke schon, vielen dank
            """),
        (.help, """
            help, what can you do, what can i ask, what can i ask you, how does this work, who are you, what are you, aiuto, cosa puoi fare, \
            che cosa puoi fare, cosa sai fare, che cosa sai fare, cosa posso chiedere, cosa posso chiederti, come funziona, chi sei, ayuda, \
            que puedes hacer, que sabes hacer, que puedo preguntar, que puedo preguntarte, como funciona, quien eres, aide, que peux tu faire, \
            que pouvez vous faire, que sais tu faire, comment ca marche, qui es tu, hilfe, was kannst du, was kann ich fragen, \
            was kann ich dich fragen, wie funktioniert das, wer bist du
            """),
    ]
}
