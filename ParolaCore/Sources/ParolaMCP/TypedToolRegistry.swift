import Foundation

/// The curated MCP tools exposed by `parola-mcp`. Each entry pairs a typed schema with
/// the bridge command it forwards to. Long-tail commands stay reachable via `parola_app_dispatch`.
public struct TypedTool: Sendable {
    public struct Property: Sendable {
        public enum Kind: Sendable {
            case string(enum: [String]? = nil)
            case boolean
            case integer
            case stringArray
            case any
        }
        /// What a path argument names, which decides how `--allow` checks it.
        public enum PathRole: Sendable {
            case file
            case folder
        }
        public let name: String
        public let kind: Kind
        public let description: String?
        public var path: PathRole?

        public static func file(_ name: String, description: String? = nil) -> Self {
            .init(name: name, kind: .string(), description: description, path: .file)
        }
        public static func files(_ name: String, description: String? = nil) -> Self {
            .init(name: name, kind: .stringArray, description: description, path: .file)
        }
        public static func folder(_ name: String, description: String? = nil) -> Self {
            .init(name: name, kind: .string(), description: description, path: .folder)
        }
        public static func string(_ name: String, enum vals: [String]? = nil, description: String? = nil) -> Self {
            .init(name: name, kind: .string(enum: vals), description: description)
        }
        public static func bool(_ name: String, description: String? = nil) -> Self {
            .init(name: name, kind: .boolean, description: description)
        }
        public static func int(_ name: String, description: String? = nil) -> Self {
            .init(name: name, kind: .integer, description: description)
        }
        public static func stringArray(_ name: String, description: String? = nil) -> Self {
            .init(name: name, kind: .stringArray, description: description)
        }
        public static func any(_ name: String, description: String? = nil) -> Self {
            .init(name: name, kind: .any, description: description)
        }

        var schema: [String: Any] {
            var s: [String: Any] = [:]
            switch kind {
            case .string(let vals):
                s["type"] = "string"
                if let vals { s["enum"] = vals }
            case .boolean:
                s["type"] = "boolean"
            case .integer:
                s["type"] = "integer"
            case .stringArray:
                s["type"] = "array"
                s["items"] = ["type": "string"]
            case .any:
                break
            }
            if let description { s["description"] = description }
            return s
        }
    }

    public let name: String
    public let bridgeCmd: String
    public let annotations: MCPToolAnnotations
    public let description: String
    public let properties: [Property]
    public let required: [String]
    public let additionalProperties: Bool
    /// Sent when a call leaves `timeoutMs` out, so the client's socket is sized from the wait the app runs.
    public let defaultTimeoutMs: Int?
    /// What the tool changes in place, as in "the library". Under `--allow` it runs only with `--allow-edits`.
    public let edits: String?

    public init(
        name: String,
        bridgeCmd: String,
        annotations: MCPToolAnnotations,
        description: String,
        properties: [Property],
        required: [String] = [],
        additionalProperties: Bool = false,
        defaultTimeoutMs: Int? = nil,
        edits: String? = nil
    ) {
        self.name = name
        self.bridgeCmd = bridgeCmd
        self.annotations = annotations
        self.description = description
        self.properties = properties
        self.required = required
        self.additionalProperties = additionalProperties
        self.defaultTimeoutMs = defaultTimeoutMs
        self.edits = edits
    }

    public var mcpTool: MCPTool {
        var schema: [String: Any] = ["type": "object"]
        var props: [String: Any] = [:]
        for p in properties { props[p.name] = p.schema }
        schema["properties"] = props
        schema["additionalProperties"] = additionalProperties
        if !required.isEmpty { schema["required"] = required }
        return MCPTool(name: name, annotations: annotations, description: description, inputSchema: AnyEncodable(schema))
    }

    public var argKeys: [String] { properties.map(\.name) }

    public func invoke(
        args: [String: Any], bridge: any BridgeProtocol, allowed: AllowedFolders? = nil
    ) async throws -> MCPToolCallResult {
        if let edits { try allowed?.requireEdits(for: name, of: edits) }
        let keys = Set(argKeys)
        var filtered = args.filter { keys.contains($0.key) }
        if let allowed { try confine(&filtered, to: allowed) }
        if let defaultTimeoutMs, filtered["timeoutMs"] == nil {
            filtered["timeoutMs"] = defaultTimeoutMs
        }
        let argsData = (try? JSONSerialization.data(withJSONObject: filtered)) ?? Data("{}".utf8)
        do {
            return MCPToolCallResult(text: try await bridge.call(bridgeCmd, argsJSON: argsData))
        } catch let failure as BridgeClient.BridgeFailure {
            throw failure.suggestingUpdate
        }
    }

    /// Puts the checked path in place of the one given, so the app opens what was checked.
    private func confine(_ args: inout [String: Any], to allowed: AllowedFolders) throws {
        for property in properties {
            guard let role = property.path, let value = args[property.name], !(value is NSNull) else { continue }
            let check = role == .file ? allowed.resolveFile : allowed.resolve
            if let path = value as? String {
                args[property.name] = try check(path)
            } else if let paths = value as? [String] {
                args[property.name] = try paths.map(check)
            } else {
                throw MCPToolError("\(property.name) must be text.")
            }
        }
    }
}

public enum TypedToolRegistry {
    private static let batchChoices: [TypedTool.Property] = [
        .string("language", description: "Language code for these files (e.g. 'en'), or 'auto'."),
        .string("model", description: "Id of a model installed on this Mac, for these files."),
        .stringArray("exportFormats", description: "Export format ids (txt, srt, vtt, json, md, ...) written for these files in place of the queue's selection; empty writes none."),
        .folder("exportDir", description: "Absolute folder path these files' exports go to, in place of beside each file."),
    ]

    private static let entryID = TypedTool.Property.string("id", description: "The entry id, as parola_search_library returns it.")

    /// The full list, in the order `tools/list` gives it.
    public static let all: [TypedTool] = [
        TypedTool(
            name: "parola_select_model",
            bridgeCmd: "selectModel",
            annotations: .writes(),
            description: "Change the model selected in the running app. Pass a variant id from parola_list_models (e.g. 'openai_whisper-large-v3_turbo').",
            properties: [.string("name", description: "Model variant id.")],
            required: ["name"],
            edits: "the app's model"
        ),
        TypedTool(
            name: "parola_transcribe_file",
            bridgeCmd: "transcribeFile",
            annotations: .writes(network: true),
            description: "Transcribe a local audio or video file with the currently selected model. Mirrors dropping the file onto the app.",
            properties: [
                .file("path", description: "Absolute path to the audio or video file."),
                .bool("translate", description: "Translate to English when supported by the model."),
            ],
            required: ["path"]
        ),
        TypedTool(
            name: "parola_transcribe_youtube",
            bridgeCmd: "transcribeYouTube",
            annotations: .writes(network: true),
            description: "Submit a link to the running app: a page on YouTube or another site, or a link straight to an audio or video file. The app downloads the audio, then transcribes.",
            properties: [
                .string("url", description: "Link to a page, or to an audio or video file."),
            ],
            required: ["url"]
        ),
        TypedTool(
            name: "parola_load_entry",
            bridgeCmd: "loadEntry",
            annotations: .writes(),
            description: "Open a library entry by id. Clears any active library filter and shows the transcript.",
            properties: [.string("id", description: "Library entry id.")],
            required: ["id"]
        ),
        TypedTool(
            name: "parola_rename_entry",
            bridgeCmd: "renameEntry",
            annotations: .writes(replaces: true),
            description: "Give a library entry a new title in the running app. The reply has the title it had before.",
            properties: [entryID, .string("title", description: "The new title, on one line.")],
            required: ["id", "title"],
            edits: "the library"
        ),
        TypedTool(
            name: "parola_set_entry_labels",
            bridgeCmd: "setEntryLabels",
            annotations: .writes(replaces: true),
            description: "Set a library entry's labels in the running app: it ends up with exactly the ones given, and an empty list clears them. With keepExisting it adds them to the ones there. The reply has the labels it had before.",
            properties: [
                entryID,
                .stringArray("labels", description: "The labels, such as Work or Interview."),
                .bool("keepExisting", description: "Keep the labels the entry has and add these. Defaults to false."),
            ],
            required: ["id", "labels"],
            edits: "the library"
        ),
        TypedTool(
            name: "parola_move_entry",
            bridgeCmd: "moveEntryToFolder",
            annotations: .writes(),
            description: "File a library entry in a folder in the running app, or take it out of its folder. The recording and its transcript stay in the library.",
            properties: [
                entryID,
                .string("folder", description: "An existing library folder, as a path such as Clients/Acme, or an empty string for none. Folders are made in the Parola app; an unknown path is an error that lists them."),
            ],
            required: ["id", "folder"],
            edits: "the library"
        ),
        TypedTool(
            name: "parola_add_entry_note",
            bridgeCmd: "addEntryNote",
            annotations: .writes(),
            description: "Add one line to a library entry's notes in the running app. The lines already there stay as they are.",
            properties: [
                entryID,
                .string("text", description: "The note, on one line."),
                .int("time", description: "The moment it is about, in whole seconds from the start of the recording. Defaults to 0."),
            ],
            required: ["id", "text"],
            edits: "the library"
        ),
        TypedTool(
            name: "parola_add_word",
            bridgeCmd: "addWord",
            annotations: .writes(),
            description: "Add an entry to the running app's Words list, which replaces a word Parola mishears in dictation and in new transcripts. An entry already there stays as it is; a heard text already there with another written form is an error, so remove that entry first.",
            properties: [
                .string("heard", description: "What Parola hears, such as post gress."),
                .string("written", description: "What it writes instead, such as Postgres."),
                .string("appliesTo", enum: ["dictation", "transcripts", "both"], description: "Where the entry runs. Defaults to both."),
            ],
            required: ["heard", "written"],
            edits: "the Words list"
        ),
        TypedTool(
            name: "parola_remove_word",
            bridgeCmd: "removeWord",
            annotations: .writes(replaces: true),
            description: "Remove one entry from the running app's Words list. The reply has the entry as it was.",
            properties: [.string("id", description: "The entry's id, as parola_list_words returns it.")],
            required: ["id"],
            edits: "the Words list"
        ),
        TypedTool(
            name: "parola_start_batch",
            bridgeCmd: "startBatch",
            annotations: .writes(replaces: true, network: true),
            description: "Submit multiple files for batch transcription. Opens the app's Queue, unless a take is recording or its Stage is showing. language, model, exportFormats and exportDir apply to these files only and leave the app's settings alone; files queued with any of them run on this Mac.",
            properties: [.files("paths", description: "Absolute file paths to enqueue.")] + batchChoices,
            required: ["paths"]
        ),
        TypedTool(
            name: "parola_add_batch_files",
            bridgeCmd: "addBatchFiles",
            annotations: .writes(replaces: true, network: true),
            description: "Append files to the current batch queue without resetting it. Takes the same per-file choices as parola_start_batch.",
            properties: [.files("paths", description: "Absolute file paths to enqueue.")] + batchChoices,
            required: ["paths"]
        ),
        TypedTool(
            name: "parola_run_prompt",
            bridgeCmd: "runPrompt",
            annotations: .writes(network: true),
            description: "Run a prompt against the currently loaded transcript. List prompts via parola_app_dispatch {command: 'listPrompts'}; pass the prompt's id or name.",
            properties: [
                .string("id", description: "Prompt id, as returned by listPrompts."),
                .string("name", description: "Alternative: prompt display name."),
            ],
            required: []
        ),
        TypedTool(
            name: "parola_get_state",
            bridgeCmd: "getState",
            annotations: .reads,
            description: "Snapshot the running app's state.",
            properties: [],
            required: []
        ),
        TypedTool(
            name: "parola_get_state_revision",
            bridgeCmd: "getStateRevision",
            annotations: .reads,
            description: "Returns a counter that rises after each bridge command that changes app state. Changes made in Parola's window don't move it.",
            properties: [],
            required: []
        ),
        TypedTool(
            name: "parola_get_accessibility_tree",
            bridgeCmd: "getAccessibilityTree",
            annotations: .reads,
            description: "Dump the main window's accessibility tree as JSON. Strictly observational — to act, always go through bridge commands.",
            properties: [
                .string("windowID", description: "Window id from parola_app_dispatch {command: 'listWindows'}. Defaults to the main window."),
                .string("filter", enum: ["actionable", "all"], description: "Filter mode. 'actionable' keeps interactive nodes only."),
            ],
            required: []
        ),
        TypedTool(
            name: "parola_screenshot",
            bridgeCmd: "screenshot",
            annotations: .writes(replaces: true),
            description: "Capture the app's main window to a PNG via ScreenCaptureKit. Returns JSON {path, width, height, bytes, windowTitle}. Needs Screen Recording permission; on denial the error includes the windowNumber for a `screencapture -l` fallback.",
            properties: [
                .string("path", description: "Bare filename for the PNG, stored under Caches/Parola/Screenshots. Defaults to a timestamped name."),
            ],
            required: []
        ),
        TypedTool(
            name: "parola_wait_for_phase",
            bridgeCmd: "waitForPhase",
            annotations: .reads,
            description: "Poll until the app's phase matches 'phase' or the timeout fires.",
            properties: [
                .string("phase", enum: ["idle", "downloadingModel", "loadingModel", "fetchingLink", "transcribing", "recording", "ready", "failed"], description: "Phase to wait for. A subtitle burn runs beside the phase; getState's burn field reports it."),
                .int("timeoutMs", description: "Max ms to wait. Defaults to 10000."),
            ],
            required: ["phase"],
            defaultTimeoutMs: 10_000
        ),
        TypedTool(
            name: "parola_wait_for_batch_job",
            bridgeCmd: "waitForBatchJob",
            annotations: .reads,
            description: "Poll until a batch job reaches a terminal status (done/failed/cancelled) or the timeout fires.",
            properties: [
                .string("jobID", description: "Batch job UUID."),
                .int("timeoutMs", description: "Max ms to wait. Defaults to 30000."),
            ],
            required: ["jobID"],
            defaultTimeoutMs: 30_000
        ),
        TypedTool(
            name: "parola_wait_for_revision",
            bridgeCmd: "waitForRevision",
            annotations: .reads,
            description: "Block until the state revision counter reaches 'min' or the timeout fires. The counter rises after each bridge command that changes app state; changes made in Parola's window don't move it.",
            properties: [
                .int("min", description: "Minimum revision value to wait for."),
                .int("timeoutMs", description: "Max ms to wait. Defaults to 10000."),
            ],
            required: ["min"],
            defaultTimeoutMs: 10_000
        ),
        TypedTool(
            name: "parola_start_dictation",
            bridgeCmd: "startDictation",
            annotations: .writes(network: true),
            description: "Start a push-to-talk dictation session.",
            properties: [],
            required: []
        ),
        TypedTool(
            name: "parola_stop_dictation",
            bridgeCmd: "stopDictation",
            annotations: .writes(network: true),
            description: "End the current dictation session and insert the cleaned-up text at the cursor.",
            properties: [],
            required: []
        ),
        TypedTool(
            name: "parola_export_transcript",
            bridgeCmd: "exportTranscript",
            annotations: .writes(),
            description: "Export the current transcript. The save panel is shown by the app.",
            properties: [
                .string("format", enum: ["txt", "md", "html", "docx", "pdf", "csv", "tsv", "srt", "vtt", "json", "jsonl", "fcpxml", "lrc", "dote", "avid"], description: "Output format."),
                .bool("includeTimestamps", description: "Embed segment timestamps in formats that support them."),
            ],
            required: ["format"]
        ),
        TypedTool(
            name: "parola_open_settings",
            bridgeCmd: "openSettings",
            annotations: .writes(),
            description: "Open the Settings window, optionally focusing a specific pane.",
            properties: [
                .string("pane", description: "Pane identifier (e.g. 'general', 'dictation')."),
            ],
            required: []
        ),
        TypedTool(
            name: "parola_reset_test_state",
            bridgeCmd: "resetTestState",
            annotations: .writes(replaces: true),
            description: "Reset the app to a clean state for tests. Only available when launched with --test-mode.",
            properties: [],
            required: []
        ),
    ]

    public static let byName: [String: TypedTool] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.name, $0) }
    )

    static let byCommand: [String: TypedTool] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.bridgeCmd, $0) }
    )

    public static let appDispatch: MCPTool = {
        let schema: [String: Any] = [
            "type": "object",
            "properties": [
                "command": ["type": "string", "description": "Bridge command name (camelCase, as returned by _handshake)."],
                "args": ["type": "object", "description": "Command arguments. Schema depends on the command.", "additionalProperties": true],
            ],
            "required": ["command"],
            "additionalProperties": false,
        ]
        return MCPTool(
            name: "parola_app_dispatch",
            annotations: .writes(replaces: true, network: true),
            description: "Generic fallback for any bridge command not exposed as a typed tool. Use _handshake to discover the catalog. Prefer typed tools when available.",
            inputSchema: AnyEncodable(schema)
        )
    }()

    /// Returns the tools emitted to `tools/list`: typed entries that don't collide with an engine
    /// tool name, plus the catch-all dispatch tool.
    public static func emittedTools(skipping engineNames: Set<String>) -> [MCPTool] {
        all.filter { !engineNames.contains($0.name) }.map(\.mcpTool) + [appDispatch]
    }
}
