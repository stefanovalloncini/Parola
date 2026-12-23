import Foundation
import ParolaCore

/// MCP tools served directly by the engine — no running app required. Exhaustively switched in `MCPServer.invoke` so registration and handling stay in sync.
public enum EngineTool: String, CaseIterable, Sendable {
    case transcribe       = "parola_transcribe"
    case listModels       = "parola_list_models"
    case listEngines      = "parola_list_engines"
    case searchLibrary    = "parola_search_library"
    case listRecent       = "parola_list_recent"
    case chaptersAndFlags = "parola_get_chapters_and_flags"
    case readEntry        = "parola_read_entry"
    case askLibrary       = "parola_ask_library"
    case libraryStats     = "parola_library_stats"
    case listWords        = "parola_list_words"
    case summarize        = "parola_summarize"
    case openApp          = "parola_open_app"

    var readsLibrary: Bool {
        switch self {
        case .transcribe, .searchLibrary, .listRecent, .chaptersAndFlags, .readEntry, .askLibrary, .libraryStats: true
        case .listModels, .listEngines, .listWords, .summarize, .openApp: false
        }
    }

    var annotations: MCPToolAnnotations {
        switch self {
        case .transcribe: .writes(replaces: true, network: true)
        case .summarize: .writes(network: true)
        case .openApp: .writes()
        case .listModels, .listEngines, .searchLibrary, .listRecent, .chaptersAndFlags, .readEntry, .askLibrary, .libraryStats, .listWords: .reads
        }
    }

    public var mcpTool: MCPTool {
        switch self {
        case .transcribe:
            return MCPTool(
                name: rawValue,
                annotations: annotations,
                description: "Transcribe an audio or video file using Parola's on-device engine. Returns the transcript, or a short report and a preview when output_path is set.",
                inputSchema: AnyEncodable([
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "Absolute path to the audio or video file. Required unless tracks is given."],
                        "tracks": [
                            "type": "array",
                            "minItems": ConversationTracks.allowed.lowerBound,
                            "maxItems": ConversationTracks.allowed.upperBound,
                            "description": "Instead of path: a conversation recorded with one file per speaker, 2 to 8 files that start at the same moment. Each file is transcribed on its own without speaker detection, and the result is one transcript where every line carries its file's speaker; a voice that leaks into another microphone is written once. With save, the entry keeps a mix of all the files as its audio.",
                            "items": [
                                "type": "object",
                                "properties": [
                                    "path": ["type": "string", "description": "Absolute path to this speaker's audio or video file."],
                                    "speaker": ["type": "string", "description": "The speaker's name. Defaults to the file's name without its extension."],
                                ],
                                "required": ["path"],
                            ],
                        ],
                        "model": ["type": "string", "description": "Model variant id (see parola_list_models). Defaults to the recommended model."],
                        "language": ["type": "string", "description": "Two-letter language code (en, it, ...). Omit to auto-detect."],
                        "format": ["type": "string", "description": "Output format: txt, md, srt, vtt, json", "enum": TranscribeFormat.allCases.map(\.rawValue)],
                        "translate": ["type": "boolean", "default": false, "description": "Translate the speech to English instead of transcribing what was said. Only engines whose parola_list_engines row reads translate=true accept it."],
                        "translate_to": ["type": "string", "description": "A language code (en, it, ...) to translate the finished transcript into with Apple Translation on this Mac, keeping both texts. The pair must already be downloaded; when it isn't, the transcript comes back untranslated with a note saying so. Unlike translate, this keeps what was said, so the two can't be combined."],
                        "initial_prompt": ["type": "string", "description": "Words or proper nouns to bias decoding toward. Whisper truncates it internally to about 111 tokens, so keep it short."],
                        "output_path": ["type": "string", "description": "Absolute path to write the transcript to, in the chosen format. Missing parent directories are created. A file already there is an error unless overwrite is true. The result then carries a short report and a preview instead of the whole transcript."],
                        "overwrite": ["type": "boolean", "default": false, "description": "Replace the file at output_path if there is one."],
                        "save": ["type": "boolean", "description": "Also store the transcript in Parola's library, where parola_search_library and parola_list_recent can find it. The entry keeps a copy of the source file, so a large recording is duplicated on disk. Left out, a setting in Parola decides, which is off unless the user turned it on."],
                        "folder": ["type": "string", "description": "With save, the existing library folder to file the entry in, as a path such as Clients/Acme. Folders are made in the Parola app; an unknown path is an error that lists them."],
                        "skip_duplicates": ["type": "boolean", "default": false, "description": "Return the existing entry's details instead of transcribing when the library already holds this exact file. Off by default: the run proceeds and the result carries a note."],
                    ],
                ] as [String: Any])
            )
        case .listModels:
            return MCPTool(
                name: rawValue,
                annotations: annotations,
                description: "List Parola's model catalog grouped by category, with installation state.",
                inputSchema: AnyEncodable(["type": "object", "properties": [String: Any]()] as [String: Any])
            )
        case .listEngines:
            return MCPTool(
                name: rawValue,
                annotations: annotations,
                description: "List registered transcription engines and their capabilities.",
                inputSchema: AnyEncodable(["type": "object", "properties": [String: Any]()] as [String: Any])
            )
        case .searchLibrary:
            return MCPTool(
                name: rawValue,
                annotations: annotations,
                description: "Full-text search over Parola's transcript library. Matches titles, transcript text, summaries, notes and speaker names, and returns entry ids with a score, the time of the first hit in the recording (absent for a title-only match), a snippet and the entry's folder when it is filed in one. Every word must appear, in the title or the transcript, ignoring case and accents; when no recording holds them all, the ones holding some come back marked. Double quotes around words, as in \"weekly sync\", match only that phrase. Tokens narrow the search: in:titles or in:transcripts, person:Anna (or person:\"Anna Moretti\"), folder:Clients, label:Work, lang:it, after:2026-10-01 and before:2026-10-31 (or after:7d, 2w, 3m, 1y). A token with a value Parola can't read counts as plain text.",
                inputSchema: AnyEncodable([
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Words, quoted phrases and tokens, such as: budget \"weekly sync\" person:Anna after:30d"],
                        "limit": ["type": "integer", "default": 10],
                        "folder": ["type": "string", "description": "Only entries in this library folder and its subfolders, as a path such as Clients/Acme."],
                    ],
                    "required": ["query"],
                ] as [String: Any])
            )
        case .listRecent:
            return MCPTool(
                name: rawValue,
                annotations: annotations,
                description: "List recent transcripts in Parola's library, each with its folder when it is filed in one.",
                inputSchema: AnyEncodable([
                    "type": "object",
                    "properties": [
                        "limit": ["type": "integer", "default": 10],
                        "folder": ["type": "string", "description": "Only entries in this library folder and its subfolders, as a path such as Clients/Acme."],
                    ],
                ] as [String: Any])
            )
        case .chaptersAndFlags:
            return MCPTool(
                name: rawValue,
                annotations: annotations,
                description: "Read a library transcript's chapters and flags as JSON: chapters (id, title, start in seconds), in time order, whether the AI wrote them or the user did; flags (id, time in seconds, optional label), the moments the user marked while listening or recording.",
                inputSchema: AnyEncodable([
                    "type": "object",
                    "properties": [
                        "id": ["type": "string", "description": "The entry id, as parola_search_library returns it."],
                    ],
                    "required": ["id"],
                ] as [String: Any])
            )
        case .readEntry:
            return MCPTool(
                name: rawValue,
                annotations: annotations,
                description: "Read a library transcript whole: its title, the day it was recorded, then one line per segment with its start time and, where known, its speaker.",
                inputSchema: AnyEncodable([
                    "type": "object",
                    "properties": [
                        "id": ["type": "string", "description": "The entry id, as parola_search_library returns it."],
                    ],
                    "required": ["id"],
                ] as [String: Any])
            )
        case .askLibrary:
            return MCPTool(
                name: rawValue,
                annotations: annotations,
                description: "Ask a question across many library transcripts. Parola searches the library for the question's words, hands the best passages to the on-device model, and returns its answer with each claim cited as [n], followed by the sources: entry id, title and the time in the recording each [n] points to. Nothing leaves this Mac. Give at most one scope: ids, folder, person, or a date range with after and before; without one the whole library is searched.",
                inputSchema: AnyEncodable([
                    "type": "object",
                    "properties": [
                        "question": ["type": "string", "description": "The question, in any language the recordings are in."],
                        "ids": ["type": "array", "items": ["type": "string"], "description": "Only these entries, as parola_search_library returns their ids."],
                        "folder": ["type": "string", "description": "Only entries in this library folder and its subfolders, as a path such as Clients/Acme."],
                        "person": ["type": "string", "description": "Only recordings where one of the speakers is this person, by name."],
                        "after": ["type": "string", "description": "Only recordings made on or after this day, as YYYY-MM-DD."],
                        "before": ["type": "string", "description": "Only recordings made on or before this day, as YYYY-MM-DD."],
                    ],
                    "required": ["question"],
                ] as [String: Any])
            )
        case .libraryStats:
            return MCPTool(
                name: rawValue,
                annotations: annotations,
                description: "Report what Parola's library holds: how many transcripts, how much audio, how long transcribing took, and the speed each model ran at. Entries in Recently Deleted are left out.",
                inputSchema: AnyEncodable(["type": "object", "properties": [String: Any]()] as [String: Any])
            )
        case .listWords:
            return MCPTool(
                name: rawValue,
                annotations: annotations,
                description: "List Parola's Words list as JSON, in the order it runs: what Parola hears and what it writes instead, on dictated text, on transcripts or on both. Each entry has the id parola_remove_word takes, and how many times it changed text.",
                inputSchema: AnyEncodable(["type": "object", "properties": [String: Any]()] as [String: Any])
            )
        case .summarize:
            return MCPTool(
                name: rawValue,
                annotations: annotations,
                description: "Transcribe an audio file and summarize it with the on-device LLM: a short summary, then its chapters with their start times. Long recordings are summarized part by part.",
                inputSchema: AnyEncodable([
                    "type": "object",
                    "properties": [
                        "path": ["type": "string"],
                        "model": ["type": "string", "description": "Model variant id (see parola_list_models). Defaults to the recommended model."],
                        "language": ["type": "string", "description": "Two-letter language code (en, it, ...). Omit to auto-detect."],
                    ],
                    "required": ["path"],
                ] as [String: Any])
            )
        case .openApp:
            return MCPTool(
                name: rawValue,
                annotations: annotations,
                description: "Launch Parola.app if it isn't running and wait until the app bridge is reachable. Call this first when the parola_* app tools report the bridge is down.",
                inputSchema: AnyEncodable([
                    "type": "object",
                    "properties": [
                        "timeoutMs": ["type": "integer", "description": "Max ms to wait for the bridge after launch. Defaults to 10000."],
                        "bundleID": ["type": "string", "enum": AppLauncher.bundleIDs, "description": "Which Parola to open. Defaults to app.parola.ParolaApp."],
                    ],
                ] as [String: Any])
            )
        }
    }
}
