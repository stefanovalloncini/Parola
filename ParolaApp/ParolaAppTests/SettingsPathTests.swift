import Foundation
import Testing
@testable import Parola

/// A text that says "Settings ▸ Words and Snippets ▸ Words" has to name rows the Settings sidebar has, and parts those rows hold.
@Suite("Settings named in texts")
struct SettingsPathTests {
    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let settingsWord = ["en": "Settings", "de": "Einstellungen", "es": "Ajustes", "fr": "Réglages", "it": "Impostazioni"]

    /// The iPhone's own settings, in texts the two apps share.
    private static let phoneNames = ["Privacy & Security", "Models on device", "General › Keyboard"]

    private struct Catalog: Decodable {
        struct Entry: Decodable { var localizations: [String: Localization]? }
        struct Localization: Decodable { var stringUnit: Unit? }
        struct Unit: Decodable { var value: String }
        var strings: [String: Entry]

        func text(_ key: String, in language: String) -> String? {
            strings[key]?.localizations?[language]?.stringUnit?.value ?? (language == "en" ? key : nil)
        }
    }

    private static func catalog() throws -> Catalog {
        let file = repository.appending(path: "ParolaApp/ParolaApp/Resources/Localizable.xcstrings")
        return try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: file))
    }

    /// What may follow "Settings ▸": a page with one of its parts, or a page of one part, in the words of one language.
    private static func paths(_ catalog: Catalog, in language: String) -> [(page: String, parts: [String])] {
        SettingsSidebarCatalog.all.flatMap(\.pages).map { page in
            let parts = page.parts.map { catalog.text($0.titleKey, in: language) ?? "?" }
            let title = page.parts.count > 1 ? page.titleKey.flatMap { catalog.text($0, in: language) } : parts.first
            return (title ?? "?", parts)
        }
    }

    /// The path in `text` that leads nowhere, nil when every one is right.
    private static func wrongPath(in text: String, word: String, paths: [(page: String, parts: [String])]) -> String? {
        for separator in ["▸", "›", "→", ">"] {
            for start in text.ranges(of: "\(word) \(separator) ") {
                // "System Settings", and names that end in the word.
                let before = text[..<start.lowerBound]
                if before.hasSuffix("System ") || before.last?.isLetter == true { continue }
                let rest = text[start.upperBound...]
                if rest.hasPrefix("%") || rest.hasPrefix("\\(") || phoneNames.contains(where: rest.hasPrefix) { continue }
                let isRight = paths.contains { page, parts in
                    guard rest.hasPrefix(page) else { return false }
                    return parts.contains(page) || parts.contains { rest.hasPrefix("\(page) \(separator) \($0)") }
                }
                if !isRight { return String(text[start.lowerBound...].prefix(70)) }
            }
        }
        return nil
    }

    @Test("every text that names a place in Settings names one that is there", arguments: settingsWord.keys.sorted())
    func textsNamePlacesThatExist(_ language: String) throws {
        let catalog = try Self.catalog()
        let paths = Self.paths(catalog, in: language)
        let word = try #require(Self.settingsWord[language])
        var read = 0
        for key in catalog.strings.keys where !Self.phoneNames.contains(where: key.contains) {
            guard let text = catalog.text(key, in: language) else { continue }
            if text.contains("\(word) ▸ ") || text.contains("\(word) › ") { read += 1 }
            if let wrong = Self.wrongPath(in: text, word: word, paths: paths) { Issue.record("\(language): \(wrong)") }
        }
        #expect(read > 10, "read \(read) texts that name Settings")
    }

    @Test("the code, the command line and the docs name places in Settings that exist")
    func sourcesNamePlacesThatExist() throws {
        let paths = Self.paths(try Self.catalog(), in: "en")
        var read = 0
        for folder in ["ParolaApp/ParolaApp", "ParolaCore/Sources", "Shared", "docs", "README.md"] {
            let root = Self.repository.appending(path: folder)
            let inside = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
            for file in inside + [root] where ["swift", "md"].contains(file.pathExtension) {
                let text = try String(contentsOf: file, encoding: .utf8)
                read += 1
                if let wrong = Self.wrongPath(in: text, word: "Settings", paths: paths) { Issue.record("\(file.lastPathComponent): \(wrong)") }
            }
        }
        #expect(read > 500, "read \(read) files")
    }

    @Test("the check itself knows a wrong path from a right one")
    func theCheckFindsWrongPaths() throws {
        let paths = Self.paths(try Self.catalog(), in: "en")
        func wrong(_ text: String) -> String? { Self.wrongPath(in: text, word: "Settings", paths: paths) }
        #expect(wrong("Turn it off in Settings ▸ Words and Snippets ▸ Words.") == nil)
        #expect(wrong("Turn it off in Settings ▸ General ▸ Show tips.") == nil)
        #expect(wrong("Allow it in System Settings → Privacy & Security.") == nil)
        #expect(wrong("Turn it off in Settings ▸ Words.") != nil)
        #expect(wrong("Choose one in Settings › Export › Prompts.") != nil)
        #expect(wrong("Pick one in Settings › Export.") != nil)
    }
}
