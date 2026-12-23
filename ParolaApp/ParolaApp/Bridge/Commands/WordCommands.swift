import Foundation
import ParolaCore
import ParolaDictation

/// The Words list and the snippets, changed in the lists the app holds so that nothing another program adds is overwritten.
extension ParolaAutomationServer {
    func wordCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "addWord",
                area: .settings,
                summary: "Adds a pair at the end of Settings ▸ Words, matching whole words. A pair already there is left as it is (added: false); a heard text already there with another written form is refused. Replies {added, word}.",
                kind: .mutating,
                args: [
                    .init(name: "heard", kind: .string(), required: true, summary: "What Parola hears"),
                    .init(name: "written", kind: .string(), required: true, summary: "What it writes instead"),
                    .init(
                        name: "appliesTo", kind: .string(enum: FindReplaceRule.AppliesTo.allCases.map(\.rawValue)), required: false,
                        summary: "Where the entry runs", defaultValue: .string(FindReplaceRule.AppliesTo.both.rawValue)
                    ),
                ],
                handler: { args, ctx in
                    let lists = ctx.model.ruleLists
                    let heard = try args.line("heard")
                    let written = try args.line("written")
                    let appliesTo = try args.optionalString("appliesTo").flatMap(FindReplaceRule.AppliesTo.init(rawValue:)) ?? .both
                    if let there = lists.wordRules.entry(heard: heard) {
                        guard there.replace == written else {
                            throw AutomationError.precondition("“\(there.find)” is in Words already, written “\(there.replace)” (id \(there.id.uuidString)). Remove that entry first to change it.")
                        }
                        return .object(["added": .bool(false), "word": Self.encode(WordRow(there))])
                    }
                    let rule = lists.addWord(heard: heard, written: written, appliesTo: appliesTo)
                    return .object(["added": .bool(true), "word": Self.encode(WordRow(rule))])
                }
            ),

            AutomationCommand(
                name: "removeWord",
                area: .settings,
                summary: "Removes one entry from Settings ▸ Words. Replies {removed} with the entry as it was; an id the list doesn't have is NOT_FOUND.",
                kind: .mutating,
                args: [.init(name: "id", kind: .string(), required: true, summary: "The entry's id")],
                handler: { args, ctx in
                    let id = try args.string("id")
                    guard let rule = UUID(uuidString: id).flatMap({ ctx.model.ruleLists.removeWord($0) }) else {
                        throw AutomationError.notFound(kind: "word", id: id)
                    }
                    return .object(["removed": Self.encode(WordRow(rule))])
                }
            ),

            AutomationCommand(
                name: "addSnippet",
                area: .dictation,
                summary: "Adds a snippet at the end of Settings ▸ Snippets. One already there is left as it is (added: false); a trigger already there with another text is refused. Replies {added, snippet}.",
                kind: .mutating,
                args: [
                    .init(name: "trigger", kind: .string(), required: true, summary: "What you say"),
                    .init(name: "replacement", kind: .string(), required: true, summary: "The text that goes in, which can have several lines and variables such as {{DATE}}"),
                ],
                handler: { args, ctx in
                    try ctx.require(.dictation)
                    let lists = ctx.model.ruleLists
                    let trigger = try args.line("trigger")
                    let replacement = try args.string("replacement")
                    if let there = lists.snippets.entries(named: trigger).first {
                        guard there.replacement == replacement else {
                            throw AutomationError.precondition("The trigger “\(there.trigger)” has another text already (id \(there.id.uuidString)). Remove that snippet first to change it.")
                        }
                        return .object(["added": .bool(false), "snippet": Self.encode(there)])
                    }
                    let snippet = lists.addSnippet(trigger: trigger, replacement: replacement)
                    return .object(["added": .bool(true), "snippet": Self.encode(snippet)])
                }
            ),

            AutomationCommand(
                name: "removeSnippet",
                area: .dictation,
                summary: "Removes one snippet. Replies {removed} with the snippet as it was; an id the list doesn't have is NOT_FOUND.",
                kind: .mutating,
                args: [.init(name: "id", kind: .string(), required: true, summary: "The snippet's id")],
                handler: { args, ctx in
                    try ctx.require(.dictation)
                    let id = try args.string("id")
                    guard let snippet = UUID(uuidString: id).flatMap({ ctx.model.ruleLists.removeSnippet($0) }) else {
                        throw AutomationError.notFound(kind: "snippet", id: id)
                    }
                    return .object(["removed": Self.encode(snippet)])
                }
            ),
        ]
    }
}
