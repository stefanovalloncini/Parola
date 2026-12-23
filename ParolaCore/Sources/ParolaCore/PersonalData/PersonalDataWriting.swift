import Foundation

/// Finds what is told by how it is written or said: e-mail addresses, street addresses and the names that follow a title or an
/// introduction, in the app's five languages.
enum PersonalDataWriting {

    // MARK: - E-mail

    private static let dot = #"(?:\.|\s(?:dot|punto|point|punkt)\s)"#
    private static let written = PersonalDataPattern(
        #"[\p{L}\p{N}][\p{L}\p{N}._%+\-]*\s?@\s?[\p{L}\p{N}](?:[\p{L}\p{N}\-]*[\p{L}\p{N}])?(?:\.[\p{L}\p{N}\-]+)*\.\p{L}{2,}"#
    )
    /// "giulia dot ferri at example dot com": said out loud and written down as words.
    private static let said: PersonalDataPattern = {
        let word = #"[\p{L}\p{N}][\p{L}\p{N}_+\-]*"#
        let join = #"(?:[._\-]|\s(?:dot|punto|point|punkt|underscore|trattino(?:\sbasso)?|gui[oó]n(?:\sbajo)?|tiret|bindestrich|unterstrich|dash|hyphen|minus)\s)"#
        let at = #"(?:\s?@\s?|\s?[(\[]at[)\]]\s?|\s(?:at|chiocciola|arroba|arobase|arrobase|klammeraffe|[äa]t)\s)"#
        let ending = #"(?:com|org|net|edu|gov|info|biz|dev|app|cloud|io|eu|it|es|fr|de|at|ch|uk|co\.uk|us|ca|ie|nl|be|pt|pl|se|dk|no|fi|example|test)"#
        return PersonalDataPattern(
            #"(?<![\p{L}\p{N}])"# + word + "(?:" + join + word + ")*" + at + word + "(?:" + dot + word + ")*?" + dot + ending + #"(?![\p{L}\p{N}])"#
        )
    }()
    /// "at" is an ordinary word too, so "look at example.com" needs more to be an address: a mail service, a joined name or a cue.
    private static let plainAt = PersonalDataPattern(#"^\p{L}+\s[aä]t\s"#)
    private static let mailHost = PersonalDataPattern(
        #"\sat\s(?:gmail|googlemail|outlook|hotmail|live|msn|yahoo|icloud|me|mac|aol|proton(?:mail)?|gmx|web|posteo|t-online|orange|wanadoo|free|laposte|sfr|libero|virgilio|tiscali|alice|tim|pec|telefonica|movistar|fastmail|zoho|mail)(?:\s|\.)"#
    )
    private static let mailCue = PersonalDataPattern(#"(?:e-?mail|mail|correo|courriel|posta|adress|address|indirizzo|scriv|write|schreib|[eé]cri)"#)

    static func emails(in text: PersonalDataText) -> [PersonalDataMatch] {
        let spoken = said.ranges(in: text).filter { range in
            let found = text.substring(range)
            guard plainAt.isFound(in: found) else { return true }
            return mailHost.isFound(in: found) || mailCue.isFound(in: text.before(range.lowerBound, 40))
        }
        return (written.ranges(in: text) + spoken).map {
            PersonalDataMatch(range: $0, kind: .email, key: text.substring($0).lowercased().filter { !$0.isWhitespace })
        }
    }

    // MARK: - Addresses

    /// A capitalized word, and what joins several in a street's or a town's name.
    private static let proper = #"(?-i:\p{Lu})[\p{L}'’.\-]*"#
    private static let small = #"(?:d[eaiou]?|del|dell[aeo]?|dei|degli|delle|de|la|las|los|el|le|les|l|du|des|d|von|der|dem|den|zum|zur|san|santa|santo|st|e|y|et|und|and|of|the)"#
    private static let words = "(?:" + proper + "|(?:" + small + #")['’\s]+(?:"# + small + #"['’\s]+)?"# + proper + #"|\d{1,2}\s"# + proper + ")"
    private static let streetName = words + #"(?:[\s\-]+"# + words + "){0,4}"
    private static let house = #"(?:,?\s*(?:n(?:umero|úmero|r|°|º|\.º|\.)?\.?\s*|civico\s+|al\s+|au\s+)?(?!(?:19|20)\d\d(?!\d))\d{1,4}(?:\s?[/\-]\s?\d{1,4})?(?:\s?[a-zA-Z](?![\p{L}\p{N}]))?(?:\s(?:bis|ter))?)"#
    private static let town = #"(?:[,\s]+(?:[A-Z]{1,2}-)?\d{5}\s+"# + proper + #"(?:[\s\-]+(?:"# + small + #"\s+)?"# + proper + #"){0,3}(?:\s*\([A-Z]{2}\))?)"#
    private static let edge = #"(?<![\p{L}\p{N}])"#
    private static let lives = #"(?:abit\p{L}*|resident\p{L}*|resid\p{L}*|vivo|vive|viviamo|viven|sto|domicili\p{L}*|habit\p{L}*|demeur\p{L}*|wohn\p{L}*|lives?|living|address\s(?:is|:)|indirizzo\s(?:è|:)|direcci[oó]n\s(?:es|:)|adresse\s(?:est|ist|:))"#

    /// The words for a street that stand before its name: Italy's and Spain's, then France's, whose number comes first.
    private static let numberedAfter = #"(?:via|viale|v\.le|vicolo|piazza|p\.zza|piazzale|piazzetta|corso|c\.so|largo|strada|contrada|localit[aà]|lungomare|lungarno|lungotevere|borgo|salita|calle|c/|avenida|avda\.?|plaza|pza\.?|paseo|camino|carretera|ronda|traves[ií]a|glorieta|callej[oó]n)"#
    private static let numberedBefore = #"(?:rue|avenue|av\.|boulevard|bd|bld|place|chemin|all[eé]e|impasse|quai|route|cours|square|passage|faubourg|sentier|villa)"#

    private static let addresses: [PersonalDataPattern] = {
        let after = numberedAfter, before = numberedBefore
        let german = #"(?:(?-i:\p{Lu})[\p{L}\-]*(?:stra(?:ß|ss)e|str\.|weg|platz|allee|gasse|ring|damm|ufer|chaussee|steig)|(?:(?-i:\p{Lu})[\p{L}.\-]*[\s\-]){1,3}(?:Stra(?:ß|ss)e|Str\.|Weg|Platz|Allee|Gasse|Ring|Damm|Ufer|Chaussee))"#
        // "Im Juli 2026" and "Platz 3" are no addresses, so these need the town as well.
        let germanPlace = #"(?-i:Am|An der|An den|Auf der|Auf dem|Im|In der|Unter den|Zum|Zur)\s"# + proper
        let english = #"(?:Street|St\.?|Road|Rd\.?|Avenue|Ave\.?|Lane|Ln\.?|Drive|Dr\.?|Boulevard|Blvd\.?|Court|Ct\.?|Place|Pl\.?|Square|Sq\.?|Terrace|Way|Close|Crescent|Highway|Hwy\.?|Parkway|Pkwy\.?|Circle|Trail|Mews|Gardens|Grove|Row|Walk|Hill)"#
        let germanHouse = #"\s+(?!(?:19|20)\d\d(?!\d))\d{1,4}(?:\s?[a-z](?![\p{L}\p{N}]))?(?:\s?[\-/]\s?\d{1,4})?(?![\p{L}\p{N}])"#
        // A full stop ends the address, except in "St. Albans".
        let place = #"(?-i:(?:St|Ft|Mt)\.|\p{Lu}(?:[\p{L}'’\-]|\.(?=\p{L}))*)"#
        let englishTown = #"(?:,?\s+(?:Apt|Apartment|Suite|Unit|Flat|Floor)\.?\s*#?\w{1,5})?(?:[,\s]+"# + place + #"(?:\s"# + place + #"){0,2})?(?:[,\s]+(?-i:[A-Z]{2}|\p{Lu}\p{L}+)\.?)?(?:[,\s]+(?-i:\d{5}(?:-\d{4})?|[A-Z]{1,2}\d[A-Z\d]?\s?\d[A-Z]{2}))"#
        return [
            edge + after + #"\s+"# + streetName + house + town + "?",
            edge + #"\d{1,4}(?:\s?(?:bis|ter|[a-d]))?,?\s+"# + before + #"\s+"# + streetName + town + "?",
            edge + german + germanHouse + town + "?",
            edge + germanPlace + germanHouse + town,
            edge + #"\d{1,5}(?-i:[A-Za-z])?\s+(?:(?-i:[NSEW]\.?|North|South|East|West)\s+)?"# + proper + #"(?:\s+"# + proper + #"){0,3}\s+(?-i:"# + english + #")(?![\p{L}\p{N}])"# + englishTown + "?",
            // Without a number only when someone is said to live there.
            edge + lives + #"(?![\p{L}\p{N}])[^.!?]{0,40}?(?<![\p{L}\p{N}])("# + after + #"\s+"# + streetName + "|" + before + #"\s+"# + streetName + "|" + german + ")",
        ].map { PersonalDataPattern($0) }
    }()

    private static let street = PersonalDataPattern(
        edge + "(?:" + numberedAfter + "|" + numberedBefore + #")\s+"# + streetName + #"|"# + edge + #"(?-i:\p{Lu})[\p{L}\-]*(?:stra(?:ß|ss)e|str\.|platz|allee|gasse)"#
    )

    static func addresses(in text: PersonalDataText) -> [PersonalDataMatch] {
        addresses.enumerated().flatMap { index, pattern in
            pattern.ranges(in: text, group: index == addresses.count - 1 ? 1 : 0)
        }.map { PersonalDataMatch(range: $0, kind: .address, key: key(of: text.substring($0))) }
    }

    /// Two mentions of one street are one address, with its number and town or without.
    static func key(of address: String) -> String {
        let name = streets(in: address).first ?? address
        return name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The ways the rest of the text may mention the street without its number: "via Giuseppe Garibaldi", then "via Garibaldi".
    static func streets(in address: String) -> [String] {
        let text = PersonalDataText(address)
        guard let range = street.ranges(in: text).first else { return [] }
        let words = text.substring(range).split(whereSeparator: \.isWhitespace).map(String.init)
        return [words.joined(separator: " ")] + (words.count > 2 ? [words[0] + " " + words[words.count - 1]] : [])
    }

    // MARK: - Names someone is introduced with

    private static let person = "(?-i:(" + #"\p{Lu}[\p{L}'’\-]+(?:\s+(?:(?:de|di|da|del|della|von|van|der|den|la|le|du)\s+)?\p{Lu}[\p{L}'’\-]+){0,3}"# + "))"
    private static let introductions: [PersonalDataPattern] = [
        edge + #"(?:(?:mr|mrs|ms|miss|dr|prof|professor|doctor|sig|sig\.ra|signor|signora|signorina|dott|dott\.ssa|dottor|dottoressa|avv|avvocato|avvocata|ing|ingegner|geom|rag|don|do[nñ]a|se[nñ]or|se[nñ]ora|se[nñ]orita|sr|sra|srta|doctora|licenciad[oa]|monsieur|madame|mademoiselle|mme|mlle|docteur|ma[iî]tre|herr|herrn|frau|hr|fr)\.?\s+){1,3}"# + person,
        edge + #"(?:my name is|my name's|name is|i am called|mi chiamo|il mio nome è|si chiama|sono il signor|me llamo|mi nombre es|se llama|je m['’]appelle|mon nom est|il s['’]appelle|elle s['’]appelle|ich hei(?:ß|ss)e|mein name ist|er hei(?:ß|ss)t|sie hei(?:ß|ss)t)\s+"# + person,
    ].map { PersonalDataPattern($0) }

    /// Names after a title ("Dr. Bennett") or an introduction ("mi chiamo …"), which need no word list to be known.
    static func introducedNames(in text: PersonalDataText) -> [Range<Int>] {
        introductions.flatMap { $0.ranges(in: text, group: 1) }
    }

    private static let plainIntroduction = PersonalDataPattern(
        edge + #"(?:my name is|my name['’]s|mi chiamo|il mio nome è|me llamo|mi nombre es|je m['’]appelle|mon nom est|ich hei(?:ß|ss)e|mein name ist)\s+(\p{L}[\p{L}'’\-]+)(?:\s+(\p{L}[\p{L}'’\-]+))?"#
    )

    /// The same in a text without capitals, where only the introduction says that a name follows: one word, or two when the second is no
    /// word a sentence goes on with.
    static func introducedNamesWithoutCapitals(in text: PersonalDataText) -> [String] {
        plainIntroduction.matches(in: text).compactMap { match in
            guard let first = Range(match.range(at: 1)) else { return nil }
            let name = text.substring(first)
            guard let second = Range(match.range(at: 2)), !PersonalDataFirstNames.goesOn(text.substring(second)) else { return name }
            return name + " " + text.substring(second)
        }
    }
}
