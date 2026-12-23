import Foundation

/// Puts the greeting and the closing someone said on lines of their own. Only line breaks and the capital after one change: a model asked to lay out an email makes up
/// the parts that are missing.
enum EmailLayout {
    private static let greeting = pattern(
        #"^((?:"# + greetings + #")(?:,?[ ]\p{Lu}[\p{L}\p{M}.'’-]*){0,4}[,.!:]?)(?<=[,.!:])[ \t]*\n?[ \t]*(?=\S)"#
    )
    private static let closing = pattern(
        #"(?<=[.!?…])\s+((?:"# + closings + #")(?:(,)?\s+\p{Lu}[\p{L}\p{M}'’-]*(?:[ ]\p{Lu}[\p{L}\p{M}'’-]*){0,2})?)([.!,]?)\s*$"#
    )

    static func laidOut(_ text: String) -> String {
        var text = text
        if let match = greeting.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(match.range, in: text),
           let words = Range(match.range(at: 1), in: text) {
            var rest = String(text[range.upperBound...])
            if !lowercased.contains(where: text.hasPrefix) { rest = rest.prefix(1).uppercased() + rest.dropFirst() }
            text = text[..<words.upperBound] + "\n\n" + rest
        }
        if let match = closing.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(match.range, in: text),
           let words = Range(match.range(at: 1), in: text), let end = Range(match.range(at: 3), in: text) {
            // "Thanks, Peter." signs off on two lines, without the stop.
            let isSigned = Range(match.range(at: 2), in: text) != nil
            let signed = isSigned ? text[words].replacing(/,\s+/, with: ",\n", maxReplacements: 1) : String(text[words]) + text[end]
            text.replaceSubrange(range, with: "\n\n" + signed)
        }
        return text
    }

    private static func pattern(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }

    /// After these German and Italian go on in lowercase.
    private static let lowercased = ["Hallo", "Guten", "Liebe", "Sehr", "Ciao", "Salve", "Buon", "Gentil", "Car"]
    private static let greetings = """
    Hi|Hello|Hey|Dear|Good [Mm]orning|Good [Aa]fternoon|Good [Ee]vening|Ciao|Salve|Buongiorno|Buonasera|Gentile|Gentili|Caro|Cara|Hola|Buenos días|\
    Buenas tardes|Buenas noches|Estimad[oa]s?|Querid[oa]s?|Bonjour|Bonsoir|Salut|Cher|Chère|Hallo|Guten Tag|Guten Morgen|Guten Abend|Liebe[r]?|\
    Sehr geehrte[r]?
    """
    private static let closings = """
    Thanks|Thank you|Many thanks|Best|Best regards|Best wishes|Kind regards|Regards|Cheers|Sincerely|See you soon|Talk soon|Grazie|Grazie mille|\
    Un saluto|Saluti|Cordiali saluti|Distinti saluti|A presto|Gracias|Muchas gracias|Un saludo|Saludos|Atentamente|Un abrazo|Hasta pronto|Merci|\
    Merci beaucoup|Cordialement|Bien à vous|[ÀA] bientôt|Danke|Vielen Dank|Viele Grüße|Liebe Grüße|Beste Grüße|Mit freundlichen Grüßen|Bis bald
    """
}
