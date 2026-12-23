import AppKit
import Foundation
import ParolaCore
import ParolaDictation

extension ParolaAutomationServer {
    func dictationHistoryCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "getDictationHistory",
                area: .test,
                summary: "Lists the dictation history settings and every record, newest first, with hasAudio and audioPending. Test-mode only.",
                kind: .sync,
                handler: { _, ctx in
                    let model = ctx.model
                    let history = model.dictationHistory
                    return .object([
                        "enabled": .bool(model.settings.dictationHistoryEnabled),
                        "on": .bool(model.dictationHistoryIsOn),
                        "retention": .string(model.settings.dictationHistoryRetentionRaw),
                        "keepsAudio": .bool(model.settings.dictationHistoryKeepsAudio),
                        "page": .string(model.dictationsPage == .history ? "history" : "saved"),
                        "records": .array(history.records.map { Self.historyValue($0, history: history) }),
                    ])
                }
            ),

            AutomationCommand(
                name: "runDictationHistoryAction",
                area: .test,
                summary: "Runs a History row action and waits for it to finish. Returns the private pasteboard text for copy and copyOriginal, and the entry ID for saveToLibrary. Test-mode only.",
                kind: .async,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Record ID"),
                    .init(
                        name: "action",
                        kind: .string(enum: ["copy", "copyOriginal", "insertAgain", "transcribeAgain", "saveToLibrary", "delete", "select"]),
                        required: true, summary: "The action to run"
                    ),
                    .init(name: "model", kind: .string(), required: false, summary: "For transcribeAgain: the model to use, else the dictation model"),
                ],
                handler: { args, ctx in
                    let model = ctx.model
                    guard let id = UUID(uuidString: try args.string("id")), model.dictationHistory.record(id: id) != nil else {
                        throw AutomationError.invalidArgs(field: "id", reason: "no such dictation")
                    }
                    var reply: [String: AutomationValue] = [:]
                    switch try args.string("action") {
                    case "copy":
                        reply["text"] = model.copyDictations([id]).map { .string($0) } ?? .null
                    case "copyOriginal":
                        reply["text"] = model.copyDictations([id], original: true).map { .string($0) } ?? .null
                    case "insertAgain":
                        reply["inserted"] = .bool(await model.insertDictationAgain(id))
                    case "transcribeAgain":
                        reply["transcribed"] = .bool(try await model.transcribeDictationAgain(id, model: args.optionalString("model")))
                    case "saveToLibrary":
                        reply["entryID"] = await model.saveDictationToLibrary(id).map { .string($0) } ?? .null
                    case "delete":
                        model.deleteDictations([id])
                    default:
                        model.dictationHistorySelection = [id]
                    }
                    await model.dictationHistory.settle()
                    return .object(reply)
                }
            ),

            AutomationCommand(
                name: "clearDictationHistory",
                area: .test,
                summary: "Deletes every dictation record, recording and trashed item. Test-mode only.",
                kind: .async,
                handler: { _, ctx in
                    ctx.model.clearDictationHistory()
                    await ctx.model.dictationHistory.settle()
                    return .object(["cleared": .bool(true)])
                }
            ),

            AutomationCommand(
                name: "seedDictationHistory",
                area: .test,
                summary: "Adds records with dates given as secondsAgo, for captures. Each row takes appName, bundleID, host, rawText, finalText, outcome (inserted, onClipboard, notInserted, empty), reason, duration, model, language, styleID, translatesInto and libraryEntryID. Test-mode only.",
                kind: .async,
                args: [
                    .init(name: "records", kind: .any, required: true, summary: "Array of record rows"),
                ],
                handler: { args, ctx in
                    guard case .array(let rows)? = args.rawValue("records") else {
                        throw AutomationError.invalidArgs(field: "records", reason: "must be an array")
                    }
                    let now = Date()
                    let seeded = rows.compactMap { row -> DictationRecord? in
                        guard case .object(let fields) = row else { return nil }
                        let text = Self.string(fields["finalText"])
                        let reason = Self.string(fields["reason"]) ?? ""
                        let outcome: DictationOutcome = switch Self.string(fields["outcome"]) {
                        case "onClipboard": .onClipboard(reason: reason)
                        case "notInserted": .notInserted(reason: reason)
                        case "empty": .empty
                        default: .inserted
                        }
                        return DictationRecord(
                            date: now.addingTimeInterval(-(Self.number(fields["secondsAgo"]) ?? 0)),
                            duration: Self.number(fields["duration"]) ?? 4,
                            bundleID: Self.string(fields["bundleID"]), appName: Self.string(fields["appName"]),
                            host: Self.string(fields["host"]),
                            rawText: Self.string(fields["rawText"]) ?? text ?? "", finalText: text ?? "", outcome: outcome,
                            model: Self.string(fields["model"]), language: Self.string(fields["language"]),
                            libraryEntryID: Self.string(fields["libraryEntryID"]),
                            translatesInto: Self.string(fields["translatesInto"]), styleID: Self.string(fields["styleID"])
                        )
                    }
                    ctx.model.dictationHistory.seed(seeded)
                    await ctx.model.dictationHistory.settle()
                    return .object(["seeded": .int(seeded.count)])
                }
            ),
        ]
    }

    private static func string(_ value: AutomationValue?) -> String? {
        if case .string(let text)? = value { return text }
        return nil
    }

    private static func number(_ value: AutomationValue?) -> Double? {
        switch value {
        case .int(let number)?: Double(number)
        case .double(let number)?: number
        default: nil
        }
    }

    @MainActor
    private static func historyValue(_ record: DictationRecord, history: DictationHistoryModel) -> AutomationValue {
        func text(_ value: String?) -> AutomationValue { value.map { .string($0) } ?? .null }
        let kind: String = switch record.outcome {
        case .inserted: "inserted"
        case .onClipboard: "onClipboard"
        case .notInserted: "notInserted"
        case .empty: "empty"
        }
        return .object([
            "id": .string(record.id.uuidString),
            "date": .double(record.date.timeIntervalSince1970),
            "duration": .double(record.duration),
            "bundleID": text(record.bundleID),
            "appName": text(record.appName),
            "host": text(record.host),
            "rawText": .string(record.rawText),
            "finalText": .string(record.finalText),
            "outcome": .string(kind),
            "reason": text(record.outcome.reason),
            "model": text(record.model),
            "language": text(record.language),
            "styleID": text(record.styleID),
            "translatesInto": text(record.translatesInto),
            "audioFileName": text(record.audioFileName),
            "libraryEntryID": text(record.libraryEntryID),
            "hasAudio": .bool(history.hasAudio(record)),
            "audioPending": .bool(history.audioPending.contains(record.id)),
            "transcribing": .bool(history.transcribing.contains(record.id)),
        ])
    }
}
