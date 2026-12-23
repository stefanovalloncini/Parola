import Foundation
import ParolaCore

extension ParolaAutomationServer {
    func modelCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "selectModel",
                area: .model,
                summary: "Selects the active transcription model without loading it. With warm: true it also warms an installed model, the way the model picker does; a model that isn't installed is selected without a download. Refused for a name that is neither in the catalog nor installed.",
                kind: .mutating,
                args: [
                    .init(name: "name", kind: .string(), required: true, summary: "Model name (e.g. openai_whisper-tiny)"),
                    .init(name: "warm", kind: .boolean, required: false, summary: "Also load an installed model into the file session, as the picker does"),
                ],
                handler: { args, ctx in
                    let name = try args.string("name")
                    // An installed model is looked up by folder, so a name with a slash could reach a folder anywhere.
                    guard ModelCatalog.variant(id: name) != nil
                        || (!name.utf8.contains(UInt8(ascii: "/")) && ctx.model.isModelInstalled(name)) else {
                        throw AutomationError.invalidArgs(field: "name", reason: "'\(name)' is not a model Parola knows; see parola_list_models")
                    }
                    if try args.optionalBool("warm") == true, ModelStore.shared.isInstalled(name) {
                        ctx.model.pickModel(name, isInstalled: true) { _ in }
                    } else {
                        ctx.model.activateModel(name)
                    }
                    return .object(["selectedModel": .string(name)])
                }
            ),

            AutomationCommand(
                name: "copyModelDetails",
                area: .model,
                summary: "Puts the selected model's details on the pasteboard, the way Help ▸ Copy Model Details does, and replies with the same text.",
                kind: .mutating,
                handler: { _, ctx in
                    ctx.model.copyModelDetails()
                    return .object(["text": .string(ctx.model.modelDetailsText())])
                }
            ),

            AutomationCommand(
                name: "downloadModel",
                area: .model,
                summary: "Starts an async download of the named model beside whatever else runs, after the downloads asked for before it. getState's downloads follows it.",
                kind: .mutating,
                args: [
                    .init(name: "name", kind: .string(), required: true, summary: "Model name to download"),
                ],
                handler: { args, ctx in
                    let name = try args.string("name")
                    guard ctx.model.downloadModel(name) else {
                        throw AutomationError.precondition("that model is downloading already")
                    }
                    return .object(["started": .bool(true), "name": .string(name)])
                }
            ),

            AutomationCommand(
                name: "changeDownload",
                area: .model,
                summary: "Pauses, resumes or cancels a download by its id in getState's downloads, as the buttons beside its bar do. Cancel removes what has come down.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "The download's id"),
                    .init(name: "action", kind: .string(enum: ["pause", "resume", "cancel"]), required: true, summary: "pause, resume or cancel"),
                ],
                handler: { args, ctx in
                    let id = try args.string("id")
                    let lane = ctx.model.modelDownload.lane
                    guard lane.download(id) != nil else { throw AutomationError.precondition("nothing is downloading under that id") }
                    switch try args.string("action") {
                    case "pause": lane.pause(id)
                    case "resume": lane.resume(id)
                    case "cancel": lane.cancel(id)
                    default: throw AutomationError.invalidArgs(field: "action", reason: "must be pause, resume or cancel")
                    }
                    return .object(["id": .string(id)])
                }
            ),

            AutomationCommand(
                name: "deleteModel",
                area: .model,
                summary: "Deletes the named installed model.",
                kind: .mutating,
                args: [
                    .init(name: "name", kind: .string(), required: true, summary: "Model name to delete"),
                ],
                handler: { args, ctx in
                    let name = try args.string("name")
                    guard name != ctx.model.settings.selectedModel else {
                        throw AutomationError.precondition("can't delete the active model; select another model first")
                    }
                    ctx.model.deleteModel(name)
                    return .object(["deleted": .string(name)])
                }
            ),

            AutomationCommand(
                name: "addModelFolder",
                area: .test,
                summary: "Test mode: Settings ▸ Local Models ▸ Add Model… with the folder panel answered by path: checks the folder, copies it into Added Models and waits for the copy. Replies {problem, addedFolders}: problem is the sentence the pane shows when the folder is refused, else null; addedFolders lists each folder in Added Models as {name, problem}.",
                kind: .mutating,
                args: [
                    .init(name: "path", kind: .string(), required: true, summary: "Absolute path of a WhisperKit model folder"),
                ],
                handler: { args, ctx in
                    let folder = URL(fileURLWithPath: try args.string("path"))
                    guard let adding = ctx.model.addModel(from: folder) else {
                        throw AutomationError.precondition("a model is being added already")
                    }
                    await adding.value
                    await ctx.model.awaitModelListRefresh()
                    return Self.addedModels(ctx.model)
                }
            ),

            AutomationCommand(
                name: "removeAddedModel",
                area: .test,
                summary: "Test mode: Remove on a model you added in Settings ▸ Local Models, which moves its folder to the Trash, and waits for it. Replies {problem, addedFolders, error}; error is the line the pane shows when the folder couldn't go.",
                kind: .mutating,
                args: [
                    .init(name: "name", kind: .string(), required: true, summary: "The added model's name, its folder's name"),
                ],
                handler: { args, ctx in
                    guard let removing = ctx.model.removeAddedModel(try args.string("name")) else {
                        throw AutomationError.precondition("that model is being removed already")
                    }
                    await removing.value
                    await ctx.model.awaitModelListRefresh()
                    guard case .object(var fields) = Self.addedModels(ctx.model) else { return .null }
                    fields["error"] = ctx.model.modelActionError.map { .string($0) } ?? .null
                    return .object(fields)
                }
            ),
        ]
    }

    static func addedModels(_ model: AppModel) -> AutomationValue {
        .object([
            "problem": model.addModelProblem.map { .string($0) } ?? .null,
            "addedFolders": .array(model.addedModelFolders.map { folder in
                .object([
                    "name": .string(folder.name),
                    "problem": folder.problem.map { .string(AppModel.addedModelText($0)) } ?? .null,
                ])
            }),
        ])
    }
}
