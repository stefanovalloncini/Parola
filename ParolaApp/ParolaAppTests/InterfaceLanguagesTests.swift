import Foundation
import Testing
@testable import Parola

@Suite("Interface languages")
struct InterfaceLanguagesTests {
    static let added = ["es", "fr", "de"]

    private func table(_ name: String, _ ext: String, _ language: String) -> [String: Any]? {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: nil, localization: language) else { return nil }
        return NSDictionary(contentsOf: url) as? [String: Any]
    }

    private func keys(_ name: String, _ language: String) -> Set<String> {
        Set((table(name, "strings", language) ?? [:]).keys).union((table(name, "stringsdict", language) ?? [:]).keys)
    }

    private func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    @Test("the app ships its interface in English, Italian, Spanish, French and German")
    func shipsFiveLanguages() {
        let shipped = Set(Bundle.main.localizations)
        #expect(Set(["en", "it", "es", "fr", "de"]).isSubset(of: shipped), "\(shipped.sorted())")
    }

    @Test("every string the Italian has is in Spanish, French and German, permission prompts included", arguments: ["Localizable", "InfoPlist"])
    func everyStringTranslated(table name: String) {
        let reference = keys(name, "it")
        #expect(!reference.isEmpty)
        for language in Self.added {
            let missing = reference.subtracting(keys(name, language))
            #expect(missing.isEmpty, "\(language) lacks \(missing.count): \(missing.sorted().prefix(5))")
        }
    }

    @Test("every String(localized:) the Mac app compiles, Shared included, has an Italian entry, so no language falls back to English for it")
    func everyLiteralHasAnEntry() throws {
        let keys = keys("Localizable", "it")
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let app = try swiftFiles(in: project.appendingPathComponent("ParolaApp"))
        let shared = try swiftFiles(in: project.deletingLastPathComponent().appendingPathComponent("Shared"))
        var missing: [String] = []
        for file in app + shared {
            let source = LocalizedLiteral.compiledOnMac(try String(contentsOf: file, encoding: .utf8))
            for literal in LocalizedLiteral.all(in: source) where !literal.hasEntry(in: keys) {
                missing.append("\(file.lastPathComponent): \(literal.parts.joined(separator: "…"))")
            }
        }
        #expect(app.count > 100)
        #expect(shared.count > 5)
        #expect(missing.isEmpty, "\(missing)")
    }

    private func swiftFiles(in folder: URL) throws -> [URL] {
        let enumerator = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        return enumerator.allObjects.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    @Test("a translation keeps the English format specifiers, in every language")
    func specifiersMatchTheEnglish() {
        let english = table("Localizable", "strings", "en") ?? [:]
        let englishPlurals = table("Localizable", "stringsdict", "en") ?? [:]
        for language in ["it"] + Self.added {
            var drift: [String] = []
            for (key, value) in table("Localizable", "strings", language) ?? [:] {
                let source = english[key] as? String ?? key
                if FormatSignature(source) != FormatSignature(value as? String ?? "") { drift.append(key) }
            }
            for (key, value) in table("Localizable", "stringsdict", language) ?? [:] {
                guard let rule = value as? [String: Any], let source = englishPlurals[key] as? [String: Any] else {
                    drift.append(key)
                    continue
                }
                if !FormatSignature.pluralRule(rule, keepsTheSpecifiersOf: source) { drift.append(key) }
            }
            #expect(drift.isEmpty, "\(language): \(drift.count) differ, e.g. \(drift.sorted().prefix(6))")
        }
    }

    @Test("the menus and buttons macOS names itself read as macOS names them")
    func systemTerms() throws {
        let expected: [String: [String: String]] = [
            "es": ["Settings…": "Ajustes…", "Cancel": "Cancelar", "Quit Parola": "Salir de Parola", "Reveal in Finder": "Mostrar en Finder"],
            "fr": ["Settings…": "Réglages…", "Cancel": "Annuler", "Quit Parola": "Quitter Parola", "Reveal in Finder": "Afficher dans le Finder"],
            "de": ["Settings…": "Einstellungen …", "Cancel": "Abbrechen", "Quit Parola": "Parola beenden", "Reveal in Finder": "Im Finder zeigen"],
        ]
        for (language, terms) in expected {
            let bundle = try bundle(language)
            for (key, value) in terms {
                #expect(bundle.localizedString(forKey: key, value: "MISSING", table: nil) == value, "\(language): \(key)")
            }
        }
    }

    /// The plural rule comes from the locale, which in the app follows the interface language.
    @Test("a count picks the plural form of its language, French writing 0 in the singular")
    func plurals() throws {
        func transcripts(_ count: Int, _ language: String) throws -> String {
            String(localized: "\(count) transcripts", bundle: try bundle(language), locale: Locale(identifier: language))
        }
        #expect(try transcripts(1, "es") == "1 transcripción")
        #expect(try transcripts(3, "es") == "3 transcripciones")
        #expect(try transcripts(0, "fr") == "0 transcription")
        #expect(try transcripts(3, "fr") == "3 transcriptions")
        #expect(try transcripts(1, "de") == "1 Transkript")
        #expect(try transcripts(3, "de") == "3 Transkripte")
    }
}

/// A `String(localized: "…")` literal as the source spells it: the fixed text between its interpolations.
private struct LocalizedLiteral {
    let parts: [String]

    /// The source without the lines macOS leaves out: `#if os(iOS)` blocks and the `#else` of `#if os(macOS)`.
    static func compiledOnMac(_ source: String) -> String {
        var onMac: [Bool?] = []
        var kept: [Substring] = []
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let directive = line.trimmingCharacters(in: .whitespaces)
            if directive.hasPrefix("#if ") {
                onMac.append(directive.contains("os(macOS)") ? !directive.contains("!os(macOS)")
                    : directive.contains("os(iOS)") ? directive.contains("!os(iOS)") : nil)
            } else if directive.hasPrefix("#else"), let last = onMac.last, let branch = last {
                onMac[onMac.count - 1] = !branch
            } else if directive.hasPrefix("#endif") {
                _ = onMac.popLast()
            } else if !onMac.contains(false) {
                kept.append(line)
            }
        }
        return kept.joined(separator: "\n")
    }

    static func all(in source: String) -> [LocalizedLiteral] {
        let marker = Array("String(localized: \"")
        let text = Array(source)
        var found: [LocalizedLiteral] = []
        var i = 0
        while i + marker.count <= text.count {
            guard text[i] == "S", text[i..<(i + marker.count)].elementsEqual(marker) else {
                i += 1
                continue
            }
            i += marker.count
            var parts: [String] = []
            var buffer = ""
            var depth = 0
            while i < text.count {
                let c = text[i]
                if depth > 0 {
                    if c == "(" { depth += 1 } else if c == ")" { depth -= 1 }
                    i += 1
                } else if c == "\\", i + 1 < text.count {
                    let next = text[i + 1]
                    i += 2
                    switch next {
                    case "(":
                        parts.append(buffer)
                        buffer = ""
                        depth = 1
                    case "n": buffer.append("\n")
                    case "t": buffer.append("\t")
                    case "u":
                        guard let close = text[i...].firstIndex(of: "}"), close > i else { continue }
                        let hex = String(text[(i + 1)..<close])
                        if let scalar = UInt32(hex, radix: 16).flatMap({ Unicode.Scalar($0) }) { buffer.unicodeScalars.append(scalar) }
                        i = close + 1
                    default: buffer.append(next)
                    }
                } else if c == "\"" {
                    break
                } else {
                    buffer.append(c)
                    i += 1
                }
            }
            parts.append(buffer)
            found.append(LocalizedLiteral(parts: parts))
        }
        return found
    }

    /// An interpolated literal is a format whose literal percent signs are doubled; a plain one is its own key.
    func hasEntry(in keys: Set<String>) -> Bool {
        guard parts.count > 1 else { return keys.contains(parts[0]) }
        let fixed = parts.map { $0.replacingOccurrences(of: "%", with: "%%") }
        let pattern = "^" + fixed.map(NSRegularExpression.escapedPattern(for:)).joined(separator: #"%(?:\d+\$)?(?:@|lld|ld|d|f|\.\d+f)"#) + "$"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let longest = fixed.max { $0.count < $1.count } ?? ""
        return keys.contains { key in
            key.contains(longest) && regex.firstMatch(in: key, range: NSRange(key.startIndex..., in: key)) != nil
        }
    }
}

/// The arguments a format string takes, by position, and how many literal percent signs it writes.
private struct FormatSignature: Equatable {
    var arguments: [Int: String] = [:]
    var percents = 0

    init(_ format: String) {
        let pattern = #/%(?:(\d+)\$)?(lld|ld|d|@|f|\.\d+f|%|#@\w+@)/#
        var next = 0
        for match in format.matches(of: pattern) {
            let type = String(match.output.2)
            if type == "%" {
                percents += 1
            } else if !type.hasPrefix("#@") {
                if let position = match.output.1.flatMap({ Int($0) }) {
                    arguments[position] = type
                } else {
                    next += 1
                    arguments[next] = type
                }
            }
        }
    }

    /// Each form of each variable uses no argument the English "other" form lacks, and the "other" form uses them all.
    static func pluralRule(_ rule: [String: Any], keepsTheSpecifiersOf source: [String: Any]) -> Bool {
        guard let format = rule["NSStringLocalizedFormatKey"] as? String,
              let sourceFormat = source["NSStringLocalizedFormatKey"] as? String,
              Set(FormatSignature(format).arguments.values) == Set(FormatSignature(sourceFormat).arguments.values)
        else { return false }
        for (name, value) in source where name != "NSStringLocalizedFormatKey" {
            guard let sourceForms = value as? [String: String], let forms = rule[name] as? [String: String],
                  let sourceOther = sourceForms["other"], let other = forms["other"] else { return false }
            let full = FormatSignature(sourceOther)
            guard FormatSignature(other) == full else { return false }
            for (category, form) in forms where !category.hasPrefix("NSString") {
                let signature = FormatSignature(form)
                guard signature.percents == full.percents,
                      signature.arguments.allSatisfy({ full.arguments[$0.key] == $0.value }) else { return false }
            }
        }
        return true
    }
}
