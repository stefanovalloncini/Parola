import ArgumentParser
import Foundation
import ParolaCore

struct Ask: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ask",
        abstract: "Ask a question across the library and print the answer with its sources.",
        discussion: "Apple Intelligence answers on this Mac from the lines that hold the question's words. Without a scope the whole library is searched."
    )

    @Argument(help: "The question, in quotes.")
    var question: String

    @Option(name: .long, help: "Only entries in this library folder and its subfolders, as a path such as Clients/Acme.")
    var folder: String?

    @Option(name: .long, help: "Only recordings where one of the speakers is this person, by name.")
    var person: String?

    @Option(name: .long, help: "Library folder to read. Defaults to the app's library.")
    var library: String?

    func validate() throws {
        if question.allSatisfy(\.isWhitespace) { throw ValidationError("Ask a question, in quotes.") }
        if folder != nil, person != nil { throw ValidationError("Give --folder or --person, not both.") }
    }

    func run() async throws {
        CLIDiagnostics.installIfWanted(alwaysOn: false)
        print(try await answer(from: LibraryReader(store: existingLibraryStore(at: library))) { try await LanguageModelFactory.makeOnDevice(instructions: $0) })
    }

    func answer(
        from reader: LibraryReader, model: @escaping @Sendable (String) async throws -> any LanguageModel
    ) async throws -> String {
        let folders = reader.folders
        let session = LibraryQuestionSession(
            scope: try scope(in: reader),
            source: LibraryStoreQuestionSource(store: reader.store) { folders },
            budget: .onDevice,
            makeModel: model
        )
        return LibraryText.answer(try await session.ask(question))
    }

    func scope(in reader: LibraryReader) throws -> LibraryQuestionScope {
        if let folder { return .folder(try reader.folder(at: folder).id) }
        guard let person else { return .all }
        do {
            return try .person(named: person, among: reader.people)
        } catch {
            throw usageError(error.localizedDescription)
        }
    }
}
