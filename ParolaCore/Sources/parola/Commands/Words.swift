import ArgumentParser
import Foundation
import ParolaCore
import ParolaDictation
import ParolaMCP

struct Words: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "words",
        abstract: "List the Words list, what Parola hears and what it writes, and add or remove a word.",
        discussion: "`list` works with Parola closed. `add` and `remove` go through the running app, which holds the list, so its automation bridge has to be on.",
        subcommands: [List.self, Add.self, Remove.self],
        defaultSubcommand: List.self
    )

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "Print the words, in the order they run.")

        @Flag(help: "Output as JSON.")
        var json: Bool = false

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            let words = TranscriptRules.wordList(from: TranscriptRules.appDomain()).map(WordRow.init)
            if json {
                print(String(decoding: try JSONEncoder.pretty.encode(words), as: UTF8.self))
            } else {
                print(words.isEmpty ? "No words yet." : words.map(Words.line).joined(separator: "\n"))
            }
        }
    }

    struct Add: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "add", abstract: "Add a word: parola words add \"post gress\" Postgres")

        @Argument(help: "What Parola hears.")
        var heard: String

        @Argument(help: "What it writes instead.")
        var written: String

        @Option(help: "Where the word is used: dictation, transcripts or both.")
        var appliesTo: FindReplaceRule.AppliesTo = .both

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            print(try await ListEdit.report { try await add(over: AppBridge()) })
        }

        func add(over bridge: AppBridge) async throws -> String {
            let reply = try await bridge.call("addWord", ["heard": heard, "written": written, "appliesTo": appliesTo.rawValue])
            return try ListEdit.added(reply, "word", as: WordRow.self, line: Words.line)
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "remove", abstract: "Remove one word.", aliases: ["rm"])

        @Argument(help: "What Parola hears, or the word's id from `parola words list --json`.")
        var word: String

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            let words = TranscriptRules.wordList(from: TranscriptRules.appDomain())
            print(try await ListEdit.report { try await remove(from: words, over: AppBridge()) })
        }

        /// `words` only finds the id: the app takes the entry out of the list it holds.
        func remove(from words: [FindReplaceRule], over bridge: AppBridge) async throws -> String {
            let found = words.entries(named: word)
            let row = try ListEdit.one(of: found.map(WordRow.init), named: word, in: "Words", id: \.id, line: Words.line)
            _ = try await bridge.call("removeWord", ["id": row.id])
            return "Removed: \(row.heard) → \(row.written)"
        }
    }

    static func line(_ word: WordRow) -> String {
        var notes: [String] = []
        if word.appliesTo != .both { notes.append(word.appliesTo.rawValue) }
        if word.regex { notes.append("regex") }
        if !word.enabled { notes.append("off") }
        return "\(word.heard) → \(word.written)" + (notes.isEmpty ? "" : "  (\(notes.joined(separator: ", ")))")
    }
}

extension FindReplaceRule.AppliesTo: ExpressibleByArgument {}

struct Snippets: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "snippets",
        abstract: "List the dictation snippets, and add or remove one.",
        discussion: "`list` works with Parola closed. `add` and `remove` go through the running app, which holds the list, so its automation bridge has to be on.",
        subcommands: [List.self, Add.self, Remove.self],
        defaultSubcommand: List.self
    )

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "Print the snippets.")

        @Flag(help: "Output as JSON.")
        var json: Bool = false

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            let snippets = Snippet.stored(in: TranscriptRules.appDomain())
            if json {
                print(String(decoding: try JSONEncoder.pretty.encode(snippets), as: UTF8.self))
            } else {
                print(snippets.isEmpty ? "No snippets yet." : snippets.map(Snippets.line).joined(separator: "\n"))
            }
        }
    }

    struct Add: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "add", abstract: "Add a snippet: parola snippets add \"my address\" \"12 Main Street\"")

        @Argument(help: "What you say.")
        var trigger: String

        @Argument(help: "The text that goes in. It can have several lines, and variables such as {{DATE}}.")
        var text: String

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            print(try await ListEdit.report { try await add(over: AppBridge()) })
        }

        func add(over bridge: AppBridge) async throws -> String {
            let reply = try await bridge.call("addSnippet", ["trigger": trigger, "replacement": text])
            return try ListEdit.added(reply, "snippet", as: Snippet.self, line: Snippets.line)
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "remove", abstract: "Remove one snippet.", aliases: ["rm"])

        @Argument(help: "What you say, or the snippet's id from `parola snippets list --json`.")
        var snippet: String

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            let snippets = Snippet.stored(in: TranscriptRules.appDomain())
            print(try await ListEdit.report { try await remove(from: snippets, over: AppBridge()) })
        }

        func remove(from snippets: [Snippet], over bridge: AppBridge) async throws -> String {
            let found = snippets.entries(named: snippet)
            let one = try ListEdit.one(of: found, named: snippet, in: "Snippets", id: \.id.uuidString, line: Snippets.line)
            _ = try await bridge.call("removeSnippet", ["id": one.id.uuidString])
            return "Removed: \(Snippets.line(one))"
        }
    }

    static func line(_ snippet: Snippet) -> String {
        let text = snippet.replacement.split(whereSeparator: \.isNewline).joined(separator: " ⏎ ")
        return "\(snippet.trigger) → \(text)" + (snippet.enabled ? "" : "  (off)")
    }
}

/// What `parola words` and `parola snippets` share when they change a list the app holds.
enum ListEdit {
    static func report(_ change: () async throws -> String) async throws -> String {
        do {
            return try await change()
        } catch let exit as ExitCode {
            throw exit
        } catch {
            let error = (error as? BridgeClient.BridgeFailure)?.suggestingUpdate ?? error
            throw AppCallFailure.report(error, unreachable: "Nothing was changed: the app holds this list, so a change goes through it. ")
        }
    }

    /// The entry the app says it has now, whether this call added it or found it.
    static func added<Item: Decodable>(_ reply: Any, _ key: String, as type: Item.Type, line: (Item) -> String) throws -> String {
        guard let fields = reply as? [String: Any], let added = fields["added"] as? Bool, let item = fields[key],
              JSONSerialization.isValidJSONObject(item) else {
            throw BridgeClient.BridgeFailure(message: "Parola answered with something this parola can't read.")
        }
        let entry = try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: item))
        return "\(added ? "Added" : "Already there"): \(line(entry))"
    }

    static func one<Item>(
        of found: [Item], named name: String, in list: String, id: (Item) -> String, line: (Item) -> String
    ) throws -> Item {
        guard let first = found.first else { throw usageError("\(list) has no “\(name)”.") }
        guard found.count == 1 else {
            let rows = found.map { "  \(id($0))  \(line($0))" }.joined(separator: "\n")
            throw usageError("“\(name)” names \(found.count) entries. Give the id of one:\n\(rows)")
        }
        return first
    }
}
