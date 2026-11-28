import Foundation
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("The toolbar field and its chips")
struct SearchFieldTests {
    private func makeModel(_ label: String) -> AppModel {
        AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(label))
    }

    @Test("a search that starts on a folder page starts with that folder as a chip, and the chip can go")
    func folderChipIsPrefilled() async throws {
        let model = makeModel("search-field-folder")
        let folder = try #require(await model.newFolder(named: "Clients", editing: false).value)
        model.browseFolder(folder.id)

        model.typeInSearchField("ann")

        #expect(model.searchQuery == "folder:Clients ann")
        #expect(model.searchFieldChips.map(\.token.text) == ["folder:Clients"])
        #expect(model.searchFieldText == "ann")

        model.typeInSearchField("anna")
        #expect(model.searchQuery == "folder:Clients anna", "a second keystroke adds nothing")

        model.setSearchFieldChips([])
        #expect(model.searchQuery == "anna")
        model.typeInSearchField("annal")
        #expect(model.searchQuery == "annal", "a chip taken off stays off while the query is open")
    }

    @Test("the whole library starts a search with no chip")
    func noChipOffAFolderPage() {
        let model = makeModel("search-field-plain")
        model.typeInSearchField("ann")
        #expect(model.searchQuery == "ann")
        #expect(model.searchFieldChips.isEmpty)
    }

    @Test("Esc clears the query and goes back to the page it was typed on, filters as they were")
    func escapeGoesBack() {
        let model = makeModel("search-field-escape")
        model.languageFilter = "it"
        model.dateRangeFilter = .month
        model.route = .statistics
        model.typeInSearchField("ann")
        #expect(model.route == .transcript)

        #expect(model.escapeSearchField())

        #expect(model.route == .statistics)
        #expect(model.languageFilter == "it" && model.dateRangeFilter == .month)
        #expect(model.searchQuery.isEmpty && model.searchRanking == nil)
        #expect(!model.escapeSearchField(), "with nothing typed, Esc is left to the field")
    }

    @Test("a token becomes a chip when its space is typed, and the field's text survives the round trip")
    func chipOnSpace() {
        let typed = SearchTokenInput.settle(chips: [], text: "budget person:Anna ")
        #expect(typed.chips.map(\.text) == ["person:Anna"])
        let query = SearchTokenInput.join(chips: typed.chips, text: typed.text)
        #expect(query == "person:Anna budget ")
        let back = SearchTokenInput.split(query)
        #expect(back.chips == typed.chips && back.text == "budget ")

        #expect(SearchTokenInput.split("person:an").chips.isEmpty, "a word still being typed stays text")
        #expect(SearchTokenInput.split("person:an").text == "person:an")
        #expect(SearchTokenInput.split(#"person:"Anna "#).chips.isEmpty, "an open quote is not finished")
        #expect(SearchTokenInput.split(SearchTokenInput.join(chips: typed.chips, text: "")).chips == typed.chips)
        #expect(SearchTokenInput.finished("person:Anna") == "person:Anna ")
        #expect(SearchTokenInput.finished("budget") == "budget")
    }
}
