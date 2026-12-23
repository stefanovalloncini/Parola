import ArgumentParser
import Foundation
import ParolaCore

extension Library {
    struct Search: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "search",
            abstract: "Search the library and print each entry with the lines that match.",
            discussion: """
            Every word must appear, ignoring case and accents. Words in double quotes match only together, so quote them for the shell \
            too: '"weekly sync"'. Tokens narrow the search: in:titles, in:transcripts, person:Anna, folder:Clients, label:Work, lang:it, \
            after:2026-10-01, before:7d.
            """
        )

        @Argument(help: "Words, quoted phrases and tokens.")
        var words: [String]

        @Option(help: "How many entries to print, best first.")
        var limit: Int = 10

        @Option(name: .long, help: "Only entries in this library folder and its subfolders, as a path such as Clients/Acme.")
        var folder: String?

        @Flag(help: "Output as JSON.")
        var json: Bool = false

        @Option(name: .long, help: "Library folder to read. Defaults to the app's library.")
        var library: String?

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            let found = try await matches(in: await LibraryReader(store: libraryStore(at: library)))
            if json {
                print(String(decoding: try JSONEncoder.pretty.encode(found), as: UTF8.self))
            } else if found.isEmpty {
                stderr("Nothing found.")
            } else {
                if found.contains(where: \.partial) { stderr("No recording holds every word. These hold some of them:") }
                print(found.map(\.text).joined(separator: "\n"))
            }
        }

        struct Match: Encodable {
            struct Line: Encodable {
                let seconds: Double
                let text: String
            }

            let id: String
            let title: String
            let recorded: String
            let folder: String?
            let partial: Bool
            /// The first matching lines; `lineCount` counts them all. Both are empty for an entry whose title, summary or notes match.
            let lines: [Line]
            let lineCount: Int

            var text: String {
                let heading = "\(id)  \(recorded)  \(title)" + (folder.map { "  (\($0))" } ?? "")
                let more = lineCount > lines.count ? ["  and \(lineCount - lines.count) more"] : []
                return ([heading] + lines.map { "  \(Timecode.format($0.seconds))  \($0.text)" } + more).joined(separator: "\n")
            }
        }

        func matches(in reader: LibraryReader) async throws -> [Match] {
            var query = words.joined(separator: " ")
            if let folder, let path = reader.folders.path(of: try reader.folder(at: folder).id) {
                query += " " + LibrarySearchQuery.Token(kind: .folder, value: path).text
            }
            let limit = max(0, limit)
            let results = await reader.store.results(
                for: query, context: LibrarySearchContext(people: reader.people, folders: reader.folders), detailLimit: limit
            )
            let entries = Dictionary(await reader.store.list().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return results.entries.prefix(limit).compactMap { match in
                guard let entry = entries[match.entryID] else { return nil }
                return Match(
                    id: entry.id, title: entry.title, recorded: LibraryText.day(entry.createdAt),
                    folder: reader.folders.folderID(of: entry).flatMap { reader.folders.path(of: $0) }, partial: match.isPartial,
                    lines: match.hits.map { hit in
                        Match.Line(seconds: hit.seconds, text: hit.snippet.split(whereSeparator: \.isNewline).joined(separator: " "))
                    },
                    lineCount: match.hitCount
                )
            }
        }
    }

    struct Show: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "show",
            abstract: "Print a stored transcript: its title, its day and each line with its time and speaker."
        )

        @Argument(help: "The entry's id, as `parola library search` prints it.")
        var entry: String

        @Option(name: .long, help: "Library folder to read. Defaults to the app's library.")
        var library: String?

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            let loaded = try await LibraryReader(store: libraryStore(at: library)).entry(entry)
            print(LibraryText.entry(title: loaded.entry.title, createdAt: loaded.entry.createdAt, transcript: loaded.document.transcript))
        }
    }

    struct Export: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "export",
            abstract: "Write a stored transcript in one of the export formats."
        )

        @Argument(help: "The entry's id, as `parola library search` prints it.")
        var entry: String

        @Option(name: .shortAndLong, help: "Output format: txt | md | html | docx | pdf | csv | tsv | srt | vtt | json | jsonl | fcpxml | lrc | dote | avid.")
        var format: ExportFormat = .txt

        @Option(name: .shortAndLong, help: "Write output to this path. Defaults to stdout; docx and pdf need it.")
        var output: String?

        @Option(name: .long, help: "Library folder to read. Defaults to the app's library.")
        var library: String?

        func validate() throws {
            if output == nil, [.docx, .pdf].contains(format) {
                throw ValidationError("\(format.rawValue) is not text: name a file with --output.")
            }
        }

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            try requireOutputFolder(for: output)
            let data = try await rendered(from: LibraryReader(store: libraryStore(at: library)))
            if let output {
                try data.write(to: URL(fileURLWithPath: output), options: .atomic)
            } else {
                print(String(decoding: data, as: UTF8.self))
            }
        }

        func rendered(from reader: LibraryReader) async throws -> Data {
            let loaded = try await reader.entry(entry)
            var spec = ExportSpec.standard(for: format)
            spec.options.documentTitle = loaded.entry.title
            spec.options.takeNotes = loaded.entry.takeNotes
            return try Exporters.exporter(for: spec).render(loaded.document.transcript)
        }
    }
}
