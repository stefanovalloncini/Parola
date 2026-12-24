import Foundation

/// Tells a name somebody gave a file from one a recorder, a phone or a chat app made up.
public enum OwnersFileName {
    /// True when any word is left once dates, numbers, ids and the words recorders use are taken away; a word nobody knows counts as the owner's.
    public static func isOwners(_ fileName: String) -> Bool {
        let name = withoutExtension(fileName).folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
        let pieces = name.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !isAppsOwn(name), !isDeviceCode(pieces) else { return false }
        let hasDigits = name.contains(where: \.isNumber)
        return pieces.contains { piece in
            if isEpisode(piece) { return true }
            guard !isRandom(piece) else { return false }
            return words(in: piece).contains { word in
                guard says(word) else { return false }
                return !recorderWords.contains(word) && !(hasDigits && dateWords.contains(word))
            }
        }
    }

    /// Only a real extension goes: "Dr. Rossi" and "24.12.2026" have none.
    private static func withoutExtension(_ fileName: String) -> String {
        guard let dot = fileName.lastIndex(of: "."), dot != fileName.startIndex else { return fileName }
        let end = fileName[fileName.index(after: dot)...]
        guard (2...5).contains(end.count), end.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }), end.contains(where: \.isLetter)
        else { return fileName }
        return String(fileName[..<dot])
    }

    /// A working file of Parola's own, or a name that is one id.
    private static func isAppsOwn(_ name: String) -> Bool {
        name.range(
            of: "^(parola-[a-z]+-)?[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    /// "DM650012", "DS_30001", "ABC_0004": a few letters and a counter. "CS4820" may be a course, so it isn't one.
    private static func isDeviceCode(_ pieces: [String]) -> Bool {
        pieces.joined().range(of: "^[A-Z]{1,4}([0-9]{5,}|0[0-9]{2,})$", options: .regularExpression) != nil
    }

    private static func isEpisode(_ piece: String) -> Bool {
        piece.range(of: "^s[0-9]{1,2}e[0-9]{1,3}$", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Letters and digits in turns, as in "dQw4w9WgXcQ", or a long hexadecimal number. "Lecture7" and "3rd" have one turn.
    private static func isRandom(_ piece: String) -> Bool {
        guard piece.count >= 8, piece.allSatisfy(\.isASCII), piece.contains(where: \.isNumber), piece.contains(where: \.isLetter) else { return false }
        let turns = zip(piece, piece.dropFirst()).count { $0.isNumber != $1.isNumber }
        return turns >= 3 || piece.allSatisfy(\.isHexDigit)
    }

    /// "NewRecording12" holds two words; digits only part them.
    private static func words(in piece: String) -> [String] {
        var words: [String] = [], word = "", last: Character?
        for character in piece {
            if !character.isLetter || (character.isUppercase && last?.isLowercase == true) {
                words.append(word)
                word = ""
            }
            if character.isLetter { word.append(character) }
            last = character
        }
        words.append(word)
        return words.map { $0.lowercased() }.filter { !$0.isEmpty }
    }

    /// One Latin letter is a part of a counter; one sign of another script can be a word.
    private static func says(_ word: String) -> Bool {
        word.count > 1 || word.unicodeScalars.contains { $0.value > 0x24F }
    }

    /// Folded and lowercased, in the languages the app speaks: what recorders, phones, cameras and chat apps put in a name, and the small words between.
    private static let recorderWords = Set("""
        new recording recordings record rec recorder audio sound voice memo memos note message file track untitled video movie clip media \
        output input temp tmp copy screen screenrecording screenrecorder newrecording voicememo voicerecording capture stereo mono wav mp3 mp4 m4a mov aac \
        aud vid img dsc dscn mvi mov gopro gopr gx gh dji pxl ptt opus zoom gmt utc whats app whatsapp telegram signal wa default unknown lr \
        the of at on from to and by in \
        neue neuer neues aufnahme aufnahmen aufzeichnung tonaufnahme sprachaufnahme sprachmemo sprachmemos sprachnachricht sprachnotiz notiz datei ton spur \
        unbenannt ohne titel kopie bildschirmaufnahme bildschirmaufzeichnung nachricht stimme von vom um uhr am der die das \
        nuova nuovo registrazione registrazioni vocale vocali messaggio nota suono traccia senza titolo copia schermo voce filmato del dello della delle di alle ore il lo la \
        nueva nuevo grabacion grabaciones voz mensaje sonido archivo pista sin titulo pantalla de el las los a \
        nouvel nouvelle nouveau enregistrement enregistrements vocal vocaux son fichier piste sans titre copie ecran voix du des le les un une
        """.split(separator: " ").map(String.init))

    /// Months and weekdays, long and short. They count as a date only beside a number: "Domenica" and "Jan" are people too.
    private static let dateWords: Set<String> = {
        var words: Set<String> = ["pm", "am", "st", "nd", "rd", "th"]
        for code in ["en_US", "de_DE", "it_IT", "es_ES", "fr_FR"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: code)
            let symbols = [
                formatter.monthSymbols, formatter.shortMonthSymbols, formatter.standaloneMonthSymbols, formatter.shortStandaloneMonthSymbols,
                formatter.weekdaySymbols, formatter.shortWeekdaySymbols, formatter.standaloneWeekdaySymbols,
            ]
            for symbol in symbols.compactMap(\.self).joined() {
                let folded = symbol.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
                words.formUnion(folded.split { !$0.isLetter }.map(String.init))
            }
        }
        return words
    }()
}
