import Foundation

/// Whether a take presses Return once its text is in: always, or when the take ends with a send word, which is left out.
struct DictationSend: Sendable, Equatable {
    var pressesReturn = false
    var endWordSends = false

    static let endWords = ["send", "invia", "enviar", "envoyer", "senden"]

    /// An app's choice over the global switches: never leaves the end word in the text, always presses Return after every take.
    func overridden(by appSends: Bool?) -> DictationSend {
        switch appSends {
        case nil: self
        case false: DictationSend()
        case true: DictationSend(pressesReturn: true, endWordSends: endWordSends)
        }
    }

    func split(_ text: String) -> (text: String, sends: Bool) {
        if endWordSends, let body = Self.strippingEndWord(text) { return (body, true) }
        return (text, pressesReturn)
    }

    /// The text without its last word when that word is a send word, ignoring case and what punctuation follows it; nil otherwise.
    static func strippingEndWord(_ text: String) -> String? {
        let trailing = text.reversed().prefix { $0.isWhitespace || $0.isPunctuation }.count
        let core = text.dropLast(trailing)
        let wordLength = core.reversed().prefix(while: \.isLetter).count
        guard wordLength > 0 else { return nil }
        let word = core.suffix(wordLength)
        guard endWords.contains(where: { word.compare($0, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) else {
            return nil
        }
        var body = core.dropLast(wordLength)
        if let before = body.last, before == "'" || before == "’" || before == "-" { return nil }
        while let last = body.last, last.isWhitespace || ",;:".contains(last) {
            body.removeLast()
        }
        return String(body)
    }
}
