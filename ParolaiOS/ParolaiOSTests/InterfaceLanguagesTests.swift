import Foundation
import Testing
@testable import Parola

@Suite("Interface languages")
struct InterfaceLanguagesTests {
    static let added = ["es", "fr", "de"]

    private func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    @Test("the app ships its interface in English, Italian, Spanish, French and German")
    func shipsFiveLanguages() {
        let shipped = Set(Bundle.main.localizations)
        #expect(Set(["en", "it", "es", "fr", "de"]).isSubset(of: shipped), "\(shipped.sorted())")
    }

    @Test("every string the Italian has is in Spanish, French and German, permission prompts included", arguments: StringCatalog.all)
    func everyStringTranslated(catalog: StringCatalog) throws {
        let strings = try catalog.strings()
        #expect(!strings.isEmpty)
        for (key, localizations) in strings where localizations["it"] != nil {
            for language in Self.added {
                let forms = localizations[language].map(StringCatalog.forms) ?? [:]
                #expect(!forms.isEmpty && !forms.values.contains(""), "\(catalog.name): \(language) lacks “\(key)”")
            }
        }
    }

    @Test("every key has an Italian entry, so no language falls back to English", arguments: StringCatalog.all)
    func everyKeyHasItalian(catalog: StringCatalog) throws {
        let missing = try catalog.strings().filter { $0.value["it"] == nil }.keys.sorted()
        #expect(missing.isEmpty, "\(catalog.name): \(missing.prefix(5))")
    }

    @Test("every String(localized:) a target compiles has an entry in its catalogs", arguments: StringCatalog.all)
    func everyLiteralHasAnEntry(catalog: StringCatalog) throws {
        let keys = Set(try catalog.strings().keys)
        var missing: [String] = []
        var scanned = 0
        for file in try catalog.swiftFiles() {
            let source = LocalizedLiteral.compiledOniOS(try String(contentsOf: file, encoding: .utf8))
            for literal in LocalizedLiteral.all(in: source) {
                scanned += 1
                if !literal.hasEntry(in: keys) { missing.append("\(file.lastPathComponent): \(literal.parts.joined(separator: "…"))") }
            }
        }
        #expect(catalog.sources.isEmpty || scanned > 0, "\(catalog.name) scanned no literal")
        #expect(missing.isEmpty, "\(catalog.name): \(missing)")
    }

    @Test("a translation keeps the English format specifiers, in every language", arguments: StringCatalog.all)
    func specifiersMatchTheEnglish(catalog: StringCatalog) throws {
        var drift: [String] = []
        for (key, localizations) in try catalog.strings() {
            let english = localizations["en"].map(StringCatalog.forms) ?? ["other": key]
            let reference = FormatSignature(english["other"] ?? english.values.first ?? key)
            for language in ["it"] + Self.added {
                guard let localization = localizations[language] else { continue }
                for (category, form) in StringCatalog.forms(localization) {
                    let signature = FormatSignature(form)
                    let keeps = category == "other" ? signature == reference
                        : signature.percents == reference.percents && signature.arguments.allSatisfy { reference.arguments[$0.key] == $0.value }
                    if !keeps { drift.append("\(language): \(key)") }
                }
            }
        }
        #expect(drift.isEmpty, "\(catalog.name): \(drift.count) differ, e.g. \(drift.sorted().prefix(6))")
    }

    @Test("Spanish and French plurals carry the many form their rules ask for")
    func pluralForms() throws {
        for catalog in StringCatalog.all {
            for (key, localizations) in try catalog.strings() {
                guard localizations["it"]?["variations"] != nil else { continue }
                for language in ["es", "fr"] {
                    let localization = try #require(localizations[language])
                    let categories = Set(StringCatalog.forms(localization).keys)
                    #expect(categories == ["one", "many", "other"], "\(language): \(key) has \(categories.sorted())")
                }
            }
        }
    }

    @Test("a count picks the plural form of its language, French writing 0 in the singular")
    func plurals() throws {
        func results(_ count: Int, _ language: String) throws -> String {
            String(localized: "\(count) results", bundle: try bundle(language), locale: Locale(identifier: language))
        }
        #expect(try results(1, "es") == "1 resultado")
        #expect(try results(3, "es") == "3 resultados")
        #expect(try results(0, "fr") == "0 résultat")
        #expect(try results(3, "fr") == "3 résultats")
        #expect(try results(1, "de") == "1 Ergebnis")
        #expect(try results(3, "de") == "3 Ergebnisse")
    }

    @Test("the names iOS gives its own settings read as iOS names them")
    func systemTerms() throws {
        let expected: [String: [String: String]] = [
            "es": ["settings.title": "Ajustes", "Cancel": "Cancelar"],
            "fr": ["settings.title": "Réglages", "Cancel": "Annuler"],
            "de": ["settings.title": "Einstellungen", "Cancel": "Abbrechen"],
        ]
        for (language, terms) in expected {
            let bundle = try bundle(language)
            for (key, value) in terms {
                #expect(bundle.localizedString(forKey: key, value: "MISSING", table: nil) == value, "\(language): \(key)")
            }
        }
    }

    @Test("the microphone prompt is shown in the interface language")
    func microphonePrompt() throws {
        let catalog = try StringCatalog.infoPlist.strings()
        let prompt = try #require(catalog["NSMicrophoneUsageDescription"])
        #expect(Set(prompt.keys) == ["en", "it", "es", "fr", "de"])
        let english = Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String
        for language in ["it"] + Self.added {
            let shown = try bundle(language).localizedString(forKey: "NSMicrophoneUsageDescription", value: "MISSING", table: "InfoPlist")
            #expect(shown != "MISSING" && shown != english, "\(language)")
        }
    }
}

/// A string catalog the iPhone and iPad targets ship, read from the source tree, and the Swift it is compiled with.
struct StringCatalog: Sendable, CustomTestStringConvertible {
    let name: String
    let tables: [String]
    let sources: [String]

    var testDescription: String { name }

    static let infoPlist = StringCatalog(name: "InfoPlist", tables: ["ParolaiOS/Resources/InfoPlist.xcstrings"], sources: [])

    static let all = [
        StringCatalog(
            name: "app",
            tables: ["ParolaiOS/Resources/Localizable.xcstrings", "SharediOS/RecordingActivity.xcstrings"],
            sources: ["../Shared", "SharediOS", "ParolaiOS"]
        ),
        StringCatalog(
            name: "keyboard",
            tables: ["ParolaiOSKeyboard/Localizable.xcstrings"],
            sources: ["ParolaiOSKeyboard", "SharediOS/DictationHandshake.swift"]
        ),
        StringCatalog(
            name: "share",
            tables: ["ParolaiOSShare/Localizable.xcstrings"],
            sources: ["ParolaiOSShare", "SharediOS/ShareInbox.swift"]
        ),
        StringCatalog(
            name: "widgets",
            tables: ["ParolaiOSWidgets/Localizable.xcstrings", "SharediOS/RecordingActivity.xcstrings"],
            sources: ["ParolaiOSWidgets", "SharediOS"]
        ),
        infoPlist,
    ]

    private static let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    func strings() throws -> [String: [String: [String: Any]]] {
        var merged: [String: [String: [String: Any]]] = [:]
        for table in tables {
            let data = try Data(contentsOf: Self.project.appendingPathComponent(table))
            let object = try JSONSerialization.jsonObject(with: data)
            let root = try #require(object as? [String: Any])
            let strings = try #require(root["strings"] as? [String: [String: Any]])
            for (key, entry) in strings {
                merged[key] = entry["localizations"] as? [String: [String: Any]] ?? [:]
            }
        }
        return merged
    }

    func swiftFiles() throws -> [URL] {
        try sources.flatMap { source -> [URL] in
            let url = Self.project.appendingPathComponent(source).standardizedFileURL
            if url.pathExtension == "swift" { return [url] }
            let enumerator = try #require(FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil))
            return enumerator.allObjects.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        }
    }

    /// The text of a localization by plural category; a plain string is the one form `other`.
    static func forms(_ localization: [String: Any]) -> [String: String] {
        if let unit = localization["stringUnit"] as? [String: Any], let value = unit["value"] as? String {
            return ["other": value]
        }
        let plural = (localization["variations"] as? [String: Any])?["plural"] as? [String: [String: Any]] ?? [:]
        return plural.compactMapValues { ($0["stringUnit"] as? [String: Any])?["value"] as? String }
    }
}

/// A `String(localized: "…")` literal as the source spells it: the fixed text between its interpolations.
private struct LocalizedLiteral {
    let parts: [String]

    /// The source without the lines iOS leaves out: `#if os(macOS)` blocks and the `#else` of `#if os(iOS)`.
    static func compiledOniOS(_ source: String) -> String {
        var oniOS: [Bool?] = []
        var kept: [Substring] = []
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let directive = line.trimmingCharacters(in: .whitespaces)
            if directive.hasPrefix("#if ") {
                oniOS.append(directive.contains("os(iOS)") ? !directive.contains("!os(iOS)")
                    : directive.contains("os(macOS)") ? directive.contains("!os(macOS)") : nil)
            } else if directive.hasPrefix("#else"), let last = oniOS.last, let branch = last {
                oniOS[oniOS.count - 1] = !branch
            } else if directive.hasPrefix("#endif") {
                _ = oniOS.popLast()
            } else if !oniOS.contains(false) {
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
        let pattern = #/%(?:(\d+)\$)?(lld|ld|d|@|f|\.\d+f|%)/#
        var next = 0
        for match in format.matches(of: pattern) {
            let type = String(match.output.2)
            if type == "%" {
                percents += 1
            } else if let position = match.output.1.flatMap({ Int($0) }) {
                arguments[position] = type
            } else {
                next += 1
                arguments[next] = type
            }
        }
    }
}
