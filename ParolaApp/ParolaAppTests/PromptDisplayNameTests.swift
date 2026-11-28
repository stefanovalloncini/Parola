import Foundation
import Testing
import ParolaCore
@testable import Parola

@Suite("Prompt display names")
struct PromptDisplayNameTests {
    @Test("the built-ins read in Italian and keep their stored names; a prompt you wrote keeps its name, even one a built-in shares")
    func italianNamesLeaveUserPromptsAlone() throws {
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        let italian = try #require(Bundle(path: path))
        let cleanup = try #require(Prompt.builtIns.first { $0.name == "Cleanup" })
        #expect(cleanup.displayName(bundle: italian) == "Pulizia")
        #expect(cleanup.name == "Cleanup")

        let yours = [Prompt(name: "Cleanup", instructions: "mine"), Prompt(name: "Mine", instructions: "do a thing")]
        #expect(yours.map { $0.displayName(bundle: italian) } == ["Cleanup", "Mine"])
        #expect(yours.map(\.name) == ["Cleanup", "Mine"])
    }

    @Test("every built-in has an Italian name, so none is left in English by a missing catalog row")
    func everyBuiltInIsTranslated() throws {
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        let italian = try #require(Bundle(path: path))
        let untranslated = Prompt.builtIns.filter { $0.displayName(bundle: italian).isEmpty }
        #expect(untranslated.isEmpty)
        let missing = Prompt.builtIns.filter {
            italian.localizedString(forKey: $0.name, value: "MISSING", table: nil) == "MISSING"
        }
        #expect(missing.isEmpty, "\(missing.map(\.name))")
    }
}
