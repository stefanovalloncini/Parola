import AppKit
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Prompts pane layout", .serialized)
struct PromptsPaneLayoutTests {
    private func makeModel() -> AppModel {
        AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("prompts-pane"))
    }

    private func host(_ model: AppModel) -> HostedWindow {
        HostedWindow(ScrollView { PromptsPane().padding() }.environment(model), width: 900, height: 2600)
    }

    private func ids(in hosted: HostedWindow) -> [String] {
        HostedAccessibility.elements(in: hosted.host).compactMap(\.identifier)
    }

    private func waitFor(_ condition: () -> Bool, in hosted: HostedWindow, sourceLocation: SourceLocation = #_sourceLocation) async {
        await waitUntil(sourceLocation: sourceLocation) {
            hosted.host.layoutSubtreeIfNeeded()
            return condition()
        }
    }

    @Test("the prompt editor is drawn like the other sheets: a title heading, a line under it, Cancel beside Save")
    func editorIsASheetFrame() throws {
        let editor = PromptEditor(
            draft: PromptEditDraft(prompt: Prompt(name: "", instructions: "", isBuiltIn: false)),
            onCommit: { _ in },
            onDuplicate: { _ in },
            onCancel: {}
        )
        let hosted = HostedWindow(editor, width: 480, height: 640)
        defer { hosted.close() }
        let elements = HostedAccessibility.elements(in: hosted.host)
        func element(_ leaf: String) throws -> HostedAccessibility.Element {
            let found = elements.first { $0.identifier?.hasSuffix(leaf) == true }
            return try #require(found, "no \(leaf)")
        }
        let title = try element("Sheet.Text.Title")
        let description = try element("Sheet.Text.Description")
        let cancel = try element("PromptEditor.Button.Cancel").frame
        let save = try element("PromptEditor.Button.Save").frame
        #expect(title.role == "AXHeading")
        #expect(title.name == String(localized: "New Prompt"))
        #expect(description.frame.maxY <= title.frame.minY)
        #expect(cancel.maxX <= save.minX)
        #expect(save.minX - cancel.maxX < 24)
    }

    @Test("Add Prompt sits above the built-in prompts, under the custom ones")
    func addPromptComesBeforeTheBuiltIns() throws {
        let model = makeModel()
        let hosted = host(model)
        defer { hosted.close() }
        let elements = HostedAccessibility.elements(in: hosted.host)
        let add = try #require(elements.first { $0.identifier?.hasSuffix("Prompts.Button.Add") == true })
        #expect(add.name == String(localized: "Add Prompt"))
        let firstBuiltIn = try #require(Prompt.builtIns.first)
        let row = try #require(elements.first { $0.words.contains(firstBuiltIn.name) })
        #expect(add.frame.minY > row.frame.maxY, "Add Prompt sits below the built-in list")
    }

    @Test("rows don't each say Built-in; the section does")
    func noPerRowKindLabel() {
        let model = makeModel()
        let hosted = host(model)
        defer { hosted.close() }
        let words = HostedAccessibility.words(in: hosted.host)
        #expect(words.filter { $0 == String(localized: "Built-in") }.count == 0)
        #expect(words.contains(String(localized: "Built-in prompts")))
        #expect(words.contains(String(localized: "Custom prompts")))
    }

    @Test("every built-in prompt can be opened")
    func builtInsOpen() {
        let model = makeModel()
        let hosted = host(model)
        defer { hosted.close() }
        let views = ids(in: hosted).filter { $0.hasSuffix("Prompts.Button.View") }
        #expect(views.count == Prompt.builtIns.count)
    }

    @Test("a built-in opens read-only, and Duplicate starts a new prompt from it")
    func viewAndDuplicate() throws {
        let builtIn = try #require(Prompt.builtIns.first)
        let viewing = PromptEditDraft(viewing: builtIn)
        #expect(viewing.isReadOnly)
        #expect(viewing.instructions == builtIn.instructions)

        let copy = viewing.duplicate()
        #expect(copy.isReadOnly == false)
        #expect(copy.isExisting == false)
        #expect(copy.id != builtIn.id)
        #expect(copy.name == String(localized: "\(builtIn.name) copy"))
        #expect(copy.instructions == builtIn.instructions)
        #expect(copy.assistantMode == viewing.assistantMode)
    }

    @Test("− on a chosen custom prompt asks first")
    func deleteAsks() async {
        let model = makeModel()
        _ = await model.promptLibrary.addUserPrompt(name: "Mine", instructions: "Do it", triggerWords: [], useSystemInstructions: true)
        let hosted = host(model)
        defer { hosted.close() }
        await waitFor({ ids(in: hosted).contains { $0.hasSuffix("Prompts.Row") } }, in: hosted)

        #expect(HostedAccessibility.press(endingWith: "Prompts.Row", in: hosted.host))
        await waitFor({
            HostedAccessibility.elements(in: hosted.host)
                .first { $0.identifier?.hasSuffix("Prompts.Button.Remove") == true }?.isEnabled == true
        }, in: hosted)
        #expect(HostedAccessibility.press(endingWith: "Prompts.Button.Remove", in: hosted.host))
        let asked = await waitUntil { hosted.window.attachedSheet != nil }
        #expect(asked, "− deleted without asking")
        let names = await model.promptLibrary.userPrompts.map(\.name)
        #expect(names == ["Mine"])
    }

    @Test("custom prompts list above the built-ins")
    func customFirst() async throws {
        let model = makeModel()
        _ = await model.promptLibrary.addUserPrompt(name: "Mine", instructions: "Do it", triggerWords: [], useSystemInstructions: true)
        let hosted = host(model)
        defer { hosted.close() }
        await waitFor({ HostedAccessibility.words(in: hosted.host).contains("Mine") }, in: hosted)
        let elements = HostedAccessibility.elements(in: hosted.host)
        let mine = try #require(elements.first { $0.words.contains("Mine") })
        let firstBuiltIn = try #require(Prompt.builtIns.first)
        let row = try #require(elements.first { $0.words.contains(firstBuiltIn.name) })
        #expect(mine.frame.minY > row.frame.maxY, "the custom prompt sits below the built-ins")
    }
}
