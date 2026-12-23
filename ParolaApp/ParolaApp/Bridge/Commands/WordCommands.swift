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
                summary: "Adds a pair at the end of Settings ▸ Words and Snippets ▸ Words, matching whole words. A pair already there, on and covering appliesTo, is left as it is (added: false); a heard text that is there in any other way is refused with its id. Replies {added, word}.",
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
                    let heard = try args.line("heard", limit: 200)
                    let written = try args.line("written", limit: 200)
                    let appliesTo = try args.optionalString("appliesTo").flatMap(FindReplaceRule.AppliesTo.init(rawValue:)) ?? .both
                    switch lists.wordRules.addition(heard: heard, written: written, appliesTo: appliesTo) {
                    case .new:
                        let rule = lists.addWord(heard: heard, written: written, appliesTo: appliesTo)
                        return .object(["added": .bool(true), "word": Self.encode(WordRow(rule))])
                    case .there(let rule):
                        return .object(["added": .bool(false), "word": Self.encode(WordRow(rule))])
                    case .refused(let rule):
                        throw AutomationError.precondition(WordRow(rule).refusal)
                    }
                }
            ),

            AutomationCommand(
                name: "removeWord",
                area: .settings,
                summary: "Removes one entry from Settings ▸ Words and Snippets ▸ Words. Replies {removed} with the entry as it was; an id the list doesn't have is NOT_FOUND.",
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
                summary: "Adds a snippet at the end of Settings ▸ Words and Snippets ▸ Snippets. One already there and on is left as it is (added: false); a trigger that is there in any other way is refused with its id. Replies {added, snippet}.",
                kind: .mutating,
                args: [
                    .init(name: "trigger", kind: .string(), required: true, summary: "What you say"),
                    .init(name: "replacement", kind: .string(), required: true, summary: "The text that goes in, which can have several lines and variables such as {{DATE}}"),
                ],
                handler: { args, ctx in
                    try ctx.require(.dictation)
                    let lists = ctx.model.ruleLists
                    let trigger = try args.line("trigger", limit: 200)
                    let replacement = try args.string("replacement")
                    try AutomationArgs.refuseControlCharacters(in: replacement, key: "replacement", except: ["\n", "\r", "\t"])
                    if let there = lists.snippets.entries(named: trigger).first {
                        guard there.replacement == replacement, there.enabled else {
                            let state = there.enabled ? "with another text" : "but switched off"
                            throw AutomationError.precondition("“\(there.trigger)” is in Snippets already, \(state) (id \(there.id.uuidString)). Remove it first, or change it in Settings ▸ Words and Snippets ▸ Snippets.")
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
