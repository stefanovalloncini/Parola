import Foundation

/// Pre-typed-tool names, still callable: each runs its typed tool, or dispatches its command.
enum LegacyAppTools {
    struct Command: Sendable {
        /// What `--allow` makes of the command. Its files are checked by its typed tool; one that takes files and has none must not pass.
        enum UnderAllow: Sendable {
            /// Reads, moves around the window, or adds a recording as the listed tools do.
            case passes
            /// Changes what is named in place, so it runs only with `--allow-edits`.
            case edits(String)
            /// Off whatever `--allow-edits` says, for the reason given.
            case never(String)
        }

        let name: String
        let underAllow: UnderAllow

        init(_ name: String, _ underAllow: UnderAllow) {
            self.name = name
            self.underAllow = underAllow
        }
    }

    static let commands: [String: Command] = [
        "parola_app_ping": .init("ping", .passes),
        "parola_app_state": .init("getState", .passes),
        "parola_app_select_model": .init("selectModel", .never("it changes a setting")),
        "parola_app_set_language": .init("setLanguage", .never("it changes a setting")),
        "parola_app_set_theme": .init("setTheme", .never("it changes a setting")),
        "parola_app_set_route": .init("setRoute", .passes),
        "parola_app_set_library_filter": .init("setLibraryFilter", .passes),
        "parola_app_transcribe_youtube": .init("transcribeYouTube", .passes),
        "parola_app_fetch_youtube_subs": .init("fetchYouTubeSubs", .passes),
        "parola_app_start_recording": .init("startRecording", .passes),
        "parola_app_stop_recording": .init("stopRecording", .passes),
        "parola_app_dictate": .init("startDictation", .passes),
        "parola_app_dictate_stop": .init("stopDictation", .passes),
        "parola_app_set_translate": .init("setTranslate", .never("it changes a setting")),
        "parola_app_set_use_streaming": .init("setUseStreaming", .never("it changes a setting")),
        "parola_app_toggle_live_captions": .init("toggleLiveCaptions", .passes),
        "parola_app_wait_for_phase": .init("waitForPhase", .passes),
        "parola_app_get_transcript": .init("getTranscript", .passes),
        "parola_app_clear_transcript": .init("clearTranscript", .passes),
        "parola_app_cancel": .init("cancel", .passes),
        "parola_app_dismiss_error": .init("dismissError", .passes),
        "parola_app_list_entries": .init("listEntries", .passes),
        "parola_app_load_entry": .init("loadEntry", .passes),
        "parola_app_delete_entry": .init("deleteEntry", .never("it deletes from the library")),
        "parola_app_download_model": .init("downloadModel", .passes),
        "parola_app_delete_model": .init("deleteModel", .never("it deletes a model")),
        "parola_app_export_transcript": .init("exportTranscript", .passes),
        "parola_app_screenshot": .init("screenshot", .passes),
        "parola_app_list_windows": .init("listWindows", .passes),
        "parola_app_list_deleted_entries": .init("listDeletedEntries", .passes),
        "parola_app_restore_entry": .init("restoreEntry", .edits("the library")),
        "parola_app_purge_entry": .init("purgeEntry", .never("it deletes from the library for good")),
        "parola_app_search": .init("search", .passes),
        "parola_app_transcribe_file": .init("transcribeFile", .passes),
        "parola_app_list_prompts": .init("listPrompts", .passes),
        "parola_app_run_prompt": .init("runPrompt", .passes),
        "parola_app_get_prompt_output": .init("getPromptOutput", .passes),
        "parola_app_start_batch": .init("startBatch", .passes),
        "parola_app_add_batch_files": .init("addBatchFiles", .passes),
        "parola_app_clear_batch": .init("clearBatch", .passes),
        "parola_app_select_batch_job": .init("selectBatchJob", .passes),
        "parola_app_get_batch_jobs": .init("getBatchJobs", .passes),
        "parola_app_summarize_latest_entry": .init("summarizeLatestEntry", .edits("the library")),
        "parola_app_reveal_cache_directory": .init("revealCacheDirectory", .passes),
        "parola_app_get_settings": .init("getSettings", .passes),
        "parola_app_set_setting": .init("setSetting", .never("it changes a setting")),
        "parola_app_open_settings": .init("openSettings", .passes),
        "parola_app_close_settings": .init("closeSettings", .passes),
    ]

    static func invoke(_ name: String, args: [String: Any], bridge: any BridgeProtocol, allowed: AllowedFolders?) async throws -> MCPToolCallResult? {
        guard let command = commands[name] else { return nil }
        if let allowed {
            switch command.underAllow {
            case .passes: break
            case .edits(let target): try allowed.requireEdits(for: name, of: target)
            case .never(let reason): throw MCPToolError("\(name) is off while the server runs with --allow: \(reason).")
            }
        }
        if let typed = TypedToolRegistry.byCommand[command.name] {
            return try await typed.invoke(args: args, bridge: bridge, allowed: allowed)
        }
        let argsData = (try? JSONSerialization.data(withJSONObject: args)) ?? Data("{}".utf8)
        return MCPToolCallResult(text: try await bridge.call(command.name, argsJSON: argsData))
    }
}
