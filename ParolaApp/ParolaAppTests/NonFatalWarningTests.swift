import Foundation
import Testing
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("Warning titles")
struct NonFatalWarningTests {
    private func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    @Test("every warning title is plain, different from the others, and translated into the four other languages")
    func titlesAreDistinctAndTranslated() throws {
        let english = WarningTitle.allCases.map { $0.text() }
        #expect(Set(english).count == english.count)
        #expect(english.allSatisfy { !$0.isEmpty })
        for language in ["it", "es", "fr", "de"] {
            let translated = try WarningTitle.allCases.map { $0.text(bundle: try bundle(language)) }
            #expect(Set(translated).count == translated.count, "\(language)")
            #expect(zip(english, translated).allSatisfy { $0 != $1 }, "\(language)")
        }
    }

    @Test("only a failed save to the library is titled as one")
    func libraryTitleIsForLibrarySaves() {
        let titled = WarningTitle.allCases.filter { $0.text().contains("library") }
        #expect(titled == [.libraryNotSaved])
    }

    @Test("a warning carries its title, and a warning with none reads as a general problem")
    func titleTravelsWithTheWarning() {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("warning-title"))
        model.warn("The audio stayed.", title: .audioNotDeleted)
        #expect(model.nonFatalWarning == "The audio stayed.")
        #expect(model.nonFatalWarningTitleText == "Couldn't delete the audio")

        model.nonFatalWarning = nil
        #expect(model.nonFatalWarningTitle == nil)

        model.nonFatalWarning = "Something with no title of its own."
        #expect(model.nonFatalWarningTitleText == "Something went wrong")
    }

    @Test("no production code raises a warning without a title: only warn(_:title:) sets one")
    func everyWarningHasATitle() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ParolaApp")
        let walker = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var scanned = 0
        var untitled: [String] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            scanned += 1
            guard url.lastPathComponent != "NonFatalWarning.swift" else { continue }
            let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains("nonFatalWarning = ") && !line.contains("nonFatalWarning = nil") {
                untitled.append("\(url.lastPathComponent):\(index + 1)")
            }
        }

        #expect(scanned > 100)
        #expect(untitled.isEmpty, Comment(rawValue: untitled.joined(separator: "\n")))
    }

    @Test("the note that Parola kept the audio is titled Audio kept")
    func audioKeptNoteHasItsTitle() {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("warning-kept"))
        model.warn("Parola kept the audio.", title: .audioKept)
        #expect(model.nonFatalWarningTitleText == "Audio kept")
    }
}
