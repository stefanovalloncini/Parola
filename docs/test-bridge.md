# Test bridge

A setting-gated local IPC that lets the `parola-mcp` server and `parola app` drive a running Parola.app. Built so an MCP client can change models, paste URLs, start recordings, and read state without anyone touching the GUI.

## What ships

| Piece | Path | Build configuration |
|---|---|---|
| In-app listener | `ParolaApp/ParolaApp/Bridge/ParolaAutomationServer.swift` | Ships in Debug and Release, gated by the `automationBridgeEnabled` setting (default on in Debug, off in Release) |
| Bridge client | `ParolaCore/Sources/ParolaMCP/BridgeClient.swift` and `AppBridge.swift`, shared by the MCP server and `parola app` | always |
| MCP tool surface | `ParolaCore/Sources/ParolaMCP/` (`TypedToolRegistry.swift` + `LegacyAppTools.swift`) | always |
| Discovery file | `~/Library/Caches/Parola/bridge.port` | written at app launch |
| Auth token | `~/Library/Caches/Parola/bridge.token` | written at app launch, `0600` |
| Discovery record | `~/Library/Caches/Parola/bridge.json` | port, token, pid, startedAt, serverVersion |
| Wire-up | `.mcp.json` at repo root | yours to create, not tracked |

Parola Dev, the `Dev` build configuration (bundle id `app.parola.ParolaApp.dev`, bridge on by default), keeps its discovery files, audit log and screenshots in `~/Library/Caches/Parola Dev/` instead, next to its own Application Support folder, defaults domain, keychain services and `parola-dev://` scheme. `parola-mcp` reads `~/Library/Caches/Parola/` only, so it drives Parola, not Parola Dev.

## How it talks

The bridge listens on TCP loopback. On startup it asks the kernel for any free port, writes that port to `~/Library/Caches/Parola/bridge.port`, and starts accepting connections.

`BridgeClient` reads the port file, opens a connection, writes one line of JSON, reads one line of JSON, and closes. One request per connection. No pooling, because there's nothing worth pooling.

Request:

```json
{"id": "uuid", "version": 2, "cmd": "selectModel", "auth": "<token from bridge.token>", "args": {"name": "openai_whisper-tiny"}}
```

Response (success):

```json
{"id": "uuid", "ok": true, "command": "selectModel", "result": {...}, "serverVersion": 2, "elapsedMs": 12}
```

Response (failure):

```json
{"id": "uuid", "ok": false, "command": "selectModel", "error": {"code": "INVALID_ARGS", "message": "missing 'name'", "details": {}}, "serverVersion": 2, "elapsedMs": 3}
```

Every dispatch hops to `@MainActor` before touching `AppModel`, so the bridge is safe to call from any queue. A request is one line of up to 16 MB; a longer line gets one `INVALID_ARGS` reply ("request line is longer than 16 MB") and the connection closes. The bridge parses each line and checks its token off the main thread, and only a request with the right token runs a command.

A `wait…` command ends when its client goes away. While one runs, the bridge keeps reading its connection. An end of stream or an error stops the wait, and the bridge sends nothing back. Bytes that arrive meanwhile wait for the next request. A request that arrives together with the end of its stream (a client that sends one line and closes its writing side) is answered, and the bridge doesn't watch for that client to leave. Any other command runs to the end even when its client hangs up. `parola-mcp` shuts its socket when the MCP client cancels a call, so cancelling a wait tool ends the wait in Parola.

The tools advertised over MCP are the typed `parola_*` set plus `parola_app_dispatch`. The `parola_app_*` names below stay callable but are no longer listed in `tools/list` — new integrations should reach for the typed tools or the `parola_app_dispatch` fallback. A `parola_app_*` name runs the typed tool for the same command when there is one, and otherwise sends its command with the arguments given, as `parola_app_dispatch` does.

## Tool reference

Every `parola_app_*` tool fails with a clean error when the bridge isn't reachable. Required arguments are bold.

| Tool | Args | What it does |
|---|---|---|
| `parola_app_ping` | — | Returns `{pong: true}`. Use to confirm the bridge is up. |
| `parola_app_state` | — | Full state snapshot: phase, route, selectedModel, language, libraryFilter, libraryOrigin, appTheme, availableModels, transcript presence, and `introduction` (`{visible, step, steps, engine, engineChoices}`). `openEntryWindows` lists the entry ids open in their own transcript windows, and `openEntriesInNewWindow` says whether a double-click routes there. While transcribing, `phaseDetail` also carries `progress`, `stage` and `hasPartialText`. |
| `parola_app_select_model` | **name** | Set selectedModel to a catalog id. It loads nothing. The bridge command `selectModel` also takes `warm: true` (through `parola_app_dispatch`), which loads an installed model into the file session the way a pick in the model picker does; a model that isn't installed is selected without a download. |
| `parola_app_set_language` | code | Two-letter language code, or empty string to auto-detect. |
| `parola_app_set_theme` | **theme** | `light` / `dark` / `system`. |
| `parola_app_set_route` | **route**, pane | `transcript` / `batch` / `queue` / `statistics` / `recentlyDeleted` / `recording`. `batch` opens the Queue with its export inspector shown. Takes the page the way the app's own controls do: clears any search and the category filter. `recording` is the take's Stage and needs a take that hasn't landed yet (`getState.recording` set, its `state` not `done`); otherwise it is `PRECONDITION`. Test mode adds `settings`: the main window shows the Settings view in place of its own content, since a background launch can't open the Settings window, and `pane` (a pane id such as `dictation` or `localModels`) picks the pane without activating the app the way `openSettings` does. A pane this deployment hides, or a `pane` with any other route, is `INVALID_ARGS`. |
| `openRecentlyDeleted` | — | Route the main window to the Recently Deleted page. Replies `{open, route}`. |
| `closeRecentlyDeleted` | — | Leave that page for the Library page. Replies `{open, route}`. |
| `goHome` | — | Show the Library page, with any filters set on it: clear the category and person filters and any search, and unload the transcript. Replies `{route}` once the list is back. |
| `goBack` | — | Follow the transcript toolbar's Back button: unload the transcript and restore the list it was opened from. Replies `{origin, route, libraryFilter, libraryBrowsingAll}` once that list is back. |
| `parola_app_set_library_filter` | category | `transcription` / `meeting` / `dictation`, or `all` or empty for the whole Library page. Clears any search and unloads the transcript, like clicking the row. |
| `parola_app_transcribe_youtube` | **url** | Paste a link to a page, or to an audio or video file, and start the download-then-transcribe flow. Replies `{started, parked}`: a link handed over during a recording or another run comes back `parked: true` and waits for that work to finish. |
| `parola_app_fetch_youtube_subs` | **url** | Same input, but fetch existing captions instead of running Whisper. Replies `{started, parked}` on the same terms. |
| `parola_app_start_recording` | source, category | Start mic (default) or systemAudio. Category (`transcription`, `meeting` or `dictation`) tags the saved entry; without one, a systemAudio take files as a meeting. |
| `parola_app_stop_recording` | — | Stop the active recording and finalize the transcript. During a count-in, or while the take is still starting, it ends the take the way Cancel does. |
| `pauseRecording` | — | Test mode: pause the take that is recording, the way the Stage's Pause does. Replies `{paused, recording}`; `paused` is false when no take is recording. |
| `resumeRecording` | — | Test mode: resume a paused take. Replies `{resumed, recording}`. |
| `addRecordingMarker` | label | Test mode: mark this moment of the take, the way ⌘B on the Stage does, or with `label` the way a pick from the marker button's menu does. Replies `{marker, recording}`; `marker` is the take's time in seconds, or `null` while nothing records or when the last mark is under a second old. `getState.recording.markerLabels` lists each marker's label, `null` for a plain one. |
| `switchRecordingMicrophone` | uid, name | Test mode: move the take's microphone to the input `uid` names (empty for System Default), as a pick in the Stage's device menu or the menu bar item's Microphone menu does: during a count-in it changes the saved microphone, while the take captures it switches this take only. Replies `{accepted, recording}`; `recording.warning` says "Switching to …" while the switch runs and why it didn't go through when it fails. A take on `installMockAudioInput` can't switch, so it keeps its input and says so. |
| `setRecordingMicMuted` | **on** | Test mode: mute or unmute the take's microphone, as Mute Microphone does on the Stage, the pill and the menu bar item. Replies `{changed, recording}`; `changed` is false for a take with no microphone or when it is already so. `getState.recording.micMuted` says whether it is muted, and `getState.recording.warning` holds the line the Stage, the pill and the menu bar item show (a switch of microphone under way, the still-paused reminder, silence), or `null`. |
| `feedTakeLevels` | **fixturePath** | Test mode: play a WAV fixture's loudness into the running take's level meter, in real time, until that take's meter goes away. For a take whose capture meters nothing, like a streaming take on `installMockStreamingTranscriber`, so its Stage band and silence warning behave as they would with a microphone. Replies `{feeding}`; `PRECONDITION` while no take meters. |
| `warmStreamingModel` | **name** | Test mode: load an installed model into the streaming cache the way arming dictation does, without arming it, and wait for the load. Replies `{resident}`; `PRECONDITION` when the model isn't installed. It unloads after the idle wait (see `setStreamingIdleTimeout`), on turning dictation off, or when the model is deleted. A no-op while `installMockStreamingTranscriber` is installed, like the app's own warm-up. |
| `setStreamingIdleTimeout` | **seconds** | Test mode: shorten how long the streaming cache keeps a model nothing holds (the app's own wait is 600 s), so an unload can be watched live. A model already waiting out the longer wait takes the new one. Replies `{seconds}`; `INVALID_ARGS` unless positive. Read the effect in `getState.models.resident`. |
| `setMockDictationTarget` | bundleID, appName, url | Test mode: pin the app (and browser URL) the next dictation takes are bound to, so per-app workflows and `{{APP}}` run without a real frontmost app. Omit `bundleID` to go back to the real frontmost app. Replies `{pinned}`. |
| `simulateCall` | **bundleID**, **event**, host, playing | Test mode: start, end or quit a call in a watched app, past the settles, without reading Core Audio or running a script. `event` is `start` (the app joins the apps using the microphone and its call starts, named from `host` when it is a browser's front tab: `meet.google.com` is Google Meet), `end` (the app leaves them and the call ends, quiet unless `playing` is true) or `quit` (it ends as a quit). An app that isn't watched is only listed. Replies `{bundleID, event, name}`. `getState.calls` shows `inProgress` (`{bundleID, name}`) and `usingMic` (`{bundleID, name, watched, inCall}`), `getState.recording.callApp` the bundle ID the take records, and `getState.recording.callEnded` the question its call's ending asks, `{call, countdown}`, or `null`. |
| `simulateCallYield` | **on** | Test mode: say a call started (`on: true`) or ended, as the watcher does once another app has held the microphone and played sound for 3 s. While one is on, a WhisperKit file run decodes 2 chunks at a time at background priority, and the Queue row and the transcribing pane say "Slowed down during your call". Replies `{callActive, slowsRuns}`. `getState.runsSlowedForCall` says whether runs are slowed now. A test-mode launch reads no calls of its own unless it is given `--watch-calls`, which starts the same watcher a normal launch runs. `--watch-meetings` starts the meeting detector a normal launch runs, so `getState.calls.usingMic` and Settings ▸ Record Meetings list the apps using the microphone now; it posts no notifications. |
| `simulateSystemSleep` | **phase**, asleepSeconds | Test mode: run what the Mac going to sleep (`sleep`) or waking (`wake`) does to the take, to Live Captions and to a reading, with the slept length (`asleepSeconds`, default 60) given instead of waited for. A reading pauses on sleep (`pausedBy: sleep`) and stays paused on wake. It never puts the Mac to sleep. Replies `{phase, recording}`. |
| `getDictationResolution` | — | Test mode: the prompt id, language and insertion mode (`paste` or `keystroke`) the next dictation take resolves to for its app, field by field (URL rule, else the app's row, else the global setting; `null` means the global one). `globalLanguage` is what the global one is: the keyboard's language when Use the keyboard's language is on and the layout names one (a test-mode launch reads `--test-keyboard-language=<code>` for it and never the real input source), else the Transcription Defaults language, where `null` is Auto. Replies `{bundleID, appName, url, promptID, language, globalLanguage, insertion}`. |
| `releaseMockStreamingStart` | — | Test mode: let a live take go on loading its model. `installMockStreamingTranscriber` with `holdStart: true` keeps the next live take arming on its model load ("Preparing … · 42 %" when the response carries `downloadFractions`) until this, a new install or `clearMocks` releases it. `clearMocks` scope `streaming` removes only the streaming mock (scope `transcriber` removes it with the file mocks); `listMocks.streamingTranscriber` says whether one is installed. Replies `{released}`. |
| `getDictationHistory` | — | Test mode: the dictation history settings and every record, newest first, with `hasAudio`, `audioPending` and `transcribing`. Replies `{enabled, on, retention, keepsAudio, page, records}`. |
| `runDictationHistoryAction` | **id**, **action** | Test mode: run a History row action and wait for it to finish. `action` is `copy`, `copyOriginal`, `insertAgain`, `transcribeAgain`, `saveToLibrary`, `delete` or `select`. Copy writes a private pasteboard, never the general one, and replies `{text}`; Insert Again goes through the captured-insertion buffer and never activates another app (`getLastInsertedText`); Save to Library replies `{entryID}`. |
| `clearDictationHistory` | — | Test mode: delete every record, recording and trashed item, memory and disk. Replies `{cleared}`. |
| `seedDictationHistory` | **records** | Test mode: add records for captures. Each row takes `secondsAgo`, `appName`, `bundleID`, `host`, `rawText`, `finalText`, `outcome` (`inserted`, `onClipboard`, `notInserted`, `empty`), `reason`, `duration`, `model`, `language`. Replies `{seeded}`. `installMockStreamingTranscriber`'s `response` takes `recordedAudio`, an absolute path, so a take keeps that file's audio for the history; the file itself is never deleted. |
| `discardRecording` | — | Test mode: the Stage's confirmed Discard. The take's audio and checkpoint are deleted and nothing is saved; a take still arming ends the way Cancel ends it, and a stopped take is left alone. Replies `{discarded, recording}`. |
| `answerRecoveryOffer` | **choice** | Test mode: answer the offer a launch makes for a take or run the last quit left behind, the way its buttons do: `open` restores it on screen, `save` keeps it in the library without opening it, `discard` deletes it (its confirmation answered yes). `getState.recoveryOffer` is the offer's kind (`recording`, `fileTranscription`) or `null`. Replies `{answered, kind}`; `answered` is false when no offer is up. |
| `parola_app_set_translate` | **on** | Toggle translate-to-English. |
| `parola_app_set_use_streaming` | **on** | Toggle the live-mic streaming path. |
| `parola_app_toggle_live_captions` | — | Show or hide the Live Captions overlay. |
| `parola_app_wait_for_phase` | **phase**, timeoutMs | Poll until phase matches or timeout fires. Returns `{matched, state}`. |
| `waitForRecordingState` | **state**, timeoutMs | Poll until the take's session reaches `state` (`arming`, `recording`, `paused`, `finishing`, `transcribing`, `done`, `failed`, or `none` for no take) or the timeout fires. Replies `{matched, observed}`, plus `recording` as `getState.recording` shows it once matched. |
| `parola_app_get_transcript` | — | The open transcript as `{text, language, modelName, segmentCount, durationSeconds}`, or null when none is loaded. `text` keeps the shape `parola_transcribe` returns: the trimmed segments joined by spaces, with no speaker labels and no paragraph breaks. A transcript with speakers also carries `speakerText`, the lines the LLM features send: one line per segment, with `Name: ` in front of the first line of each speaker's run. Neither is the text Copy Transcript and Share give people; that text breaks paragraphs at pauses and names the speakers once two or more talk. |
| `parola_app_clear_transcript` | — | Drop the in-memory transcript. |
| `parola_app_list_entries` | category, limit | Library entries with id, title (as stored), displayTitle (what the rows show), category, createdAt, durationSeconds, language, and `audioDeletedAt` (seconds since 1970 when the entry's audio was deleted, null otherwise). |
| `parola_app_load_entry` | **id** | Open a library entry by id — into the main pane, or into its own window when `openEntriesInNewWindow` is on. |
| `openEntryInNewWindow` | **entryID** | Open a library entry in its own read-only transcript window, the way ⇧⌘N and the row's context menu do. The window is titled after the entry. Replies `{opened, reason, openEntryWindows}`; `opened: false` when the library has no such entry or no window scene is ready yet. |
| `retranscribeEntry` | **entryID**, model, language, service | Run that entry's own audio again into the same entry, the way the Model and Language menus in the inspector's Details do. It opens the entry first if it isn't the one showing. Omitted arguments keep what the entry carries; `language: ""` means Auto. Test mode only: `service` is the id of an online service the Model menu offers for this entry, and the audio goes there. The entry keeps its id, title, labels, category and date; its favorites, notes, summary, translation, speaker map and card metadata are replaced. The transcript it replaces, with the edits made to it, is kept beside the entry until `keepTranscript` (or the next re-run) settles it. Replies `{entryID, model, language}`; `PRECONDITION` for an entry with no audio or while another re-run is going. |
| `compareWithPrevious` | **entryID**, ignoresPunctuationAndCase, limit | Compare an entry's transcript with the one its last re-run replaced, as Transcript ▸ Compare with Previous does, opening the entry first if it isn't the one showing. `ignoresPunctuationAndCase` (default `true`) counts only changed words. Replies `{entryID, changes, previous, current, items}`: each side's `model`, `language` and `transcribedAt` (seconds since 1970), and up to `limit` (default 200) changes in order, each `{kind, start, end, removed, added}` with `kind` `added`, `removed` or `replaced` and times in seconds. `PRECONDITION` when the entry keeps no previous transcript. |
| `keepTranscript` | **entryID**, **side** | Press Keep This One in the comparison, opening the entry first. `previous` puts back the replaced transcript as a re-run that made it would land: favorites go back to the take's markers, notes and the speaker map are cleared, flags stay, and the card metadata is written again. `current` keeps the transcript the entry shows and drops the other. Edit ▸ Undo takes either back. Replies `{entryID, kept}`; `PRECONDITION` when the entry keeps no previous transcript. |
| `openComparison` | **entryID** | Test mode: open Compare with Previous in the main window on that entry, as Transcript ▸ Compare with Previous does, opening the entry first. Replies `{entryID, opened}`; `PRECONDITION` when the entry keeps no previous transcript. |
| `parola_app_delete_entry` | **id** | Move an entry to Recently Deleted. |
| `trimEntry` | **id**, **remove** | Cut parts out of an entry's recording, as Transcript ▸ Trim Audio… does once Trim is pressed. `remove` is `[[start, end], …]` in seconds of the recording as it is; a part that reaches the end runs to the end of the file. The entry as it was moves to Recently Deleted as its own entry, and playback of the entry stops first. For a recording with video each cut moves to the nearest frame start and the picture is encoded again, which takes minutes for a long recording; `removedSeconds` is what was cut after that. Replies `{entryID, originalEntryID, duration, removedSeconds, droppedSegments, droppedFlags}`. `PRECONDITION`, with the reason the menu item is dimmed for or the trim stopped for, when the entry has no audio, was made from a hand-picked track, has parts that couldn't be read, has video in a codec or kind of file the trim doesn't write (anything but H.264 or HEVC in a `.mov`, `.mp4` or `.m4v`), a second picture track, transparency, subtitle or chapter tracks or sound that starts after the picture, has video on a library disk that can't clone, or a run, a take or an AI request still uses it. `getState.trimming` lists the trims under way as `{entryID, progress}`. |
| `restoreTrimmedOriginal` | **id** | Put a trimmed entry's recording back as it was before the trim, as Restore Original under its title does once its alert is confirmed; the trimmed version moves to Recently Deleted. Replies `{entryID, duration}`; `PRECONDITION` when the original is no longer in Recently Deleted or the entry is busy. |
| `openTrimSheet` | **id**, lines | Test mode: open Trim Audio… on the entry, as the Transcript menu does, or Cut from Recording… with `lines` (segment ids), as the selection bar does. Replies `{open}`, the entry the sheet is open on; `PRECONDITION`, with the reason the menu item is dimmed for, when the entry can't be trimmed. When the file itself can't be trimmed whatever is cut (two sound tracks, a picture in another codec and the like), the sheet opens on the reason, with only Done. |
| `closeTrimSheet` | — | Test mode: close the sheet as Cancel does, stopping a trim it started. Replies `{open}`, `null` once closed. |
| `detectSpeakersAgain` | count | Test mode: Transcript ▸ Detect Speakers Again on the open transcript, with `count` speakers or Auto. Replies `{started, available}`: whether the menu item is enabled now, and whether a detection began. |
| `deleteEntryAudio` | **id** | Delete an entry's audio and keep its transcript, as Transcript ▸ Delete Audio… does once its alert is confirmed; playback of that entry stops first. Replies `{entryID, audioDeletedAt}`; `PRECONDITION`, with the reason the menu item is dimmed for, when the entry has no audio, isn't transcribed yet, or a run or a take still uses it. The audio of the copies a trim of the entry left in Recently Deleted goes too. It can't be undone. |
| `askToDeleteEntriesAudio` | **ids** | Test mode: Delete Audio… from the row menu of a selection. Several entries raise one alert for those whose audio can go; one entry raises the single alert. Replies `{bulk, single}`: `bulk` is `{entryIDs, bytes, skipped, title, message}` while the alert for several is up, `single` the entry id of the single alert. |
| `answerBulkAudioDeletion` | **choice** | Test mode: press `delete` or `cancel` on the alert `askToDeleteEntriesAudio` raised for several entries, and wait for the deletes. Replies `{answered, notice}`, `notice` as `getState.exportNotice`; `answered` is false when no such alert is up. |
| `setKeepOnlyTranscript` | **on** | Test mode: flip Settings ▸ General ▸ Keep only the transcript as its switch does. Off is at once and drops every waiting removal; on raises the switch's question and changes nothing until `answerKeepOnlyTranscript` answers it. Replies `getAudioRemovals`' state. |
| `answerKeepOnlyTranscript` | **choice** | Test mode: press `confirm` (Delete Audio After a Day) or `cancel` on that question. Replies `{answered, audioRemovals}`; `answered` is false when no question is up. |
| `getAudioRemovals` | — | Test mode: `{on, asking, question, waiting, keeping}`: the switch, whether its question is up and its text, each audio waiting to be deleted as `{entryID, dueAt, audioFilename, audioBytes}` (`dueAt` in seconds since 1970), and the entries whose audio stays for good this launch. |
| `keepEntryAudio` | **entryID** | Test mode: Keep Audio in an entry's Details while its audio waits. Replies `getAudioRemovals`' state. |
| `sweepAudioRemovals` | aheadSeconds | Test mode: take the look the launch and the hourly timer take at the waiting audio (neither runs in a test-mode launch), as if `aheadSeconds` (default 0) more had passed on the wall clock; the clock is put back afterwards. Replies `getAudioRemovals`' state. |
| `parola_app_download_model` | **name** | Trigger a download from inside the app. Progress shows in the UI. |
| `parola_app_delete_model` | **name** | Delete a downloaded model. |
| `addModelFolder` | **path** | Test mode: Settings ▸ Models ▸ Add Model… with the folder panel answered by `path`, waiting for the copy. Replies `{problem, addedFolders}`: `problem` is the sentence the pane shows for a folder it refuses, else `null`; `addedFolders` lists each folder in Added Models as `{name, problem}`. |
| `removeAddedModel` | **name** | Test mode: Remove on a model you added, which moves its folder to the Trash, waiting for it. Replies `{problem, addedFolders, error}`. In a sandbox the Trash is the real one: macOS ignores `CFFIXED_USER_HOME` for it. |
| `copyModelDetails` | — | Put the selected model's details on the pasteboard, the way Help ▸ Copy Model Details does: name, identifier, engine, catalog source, install state, path, size on disk and language coverage. Replies `{text}` with the same block. |
| `parola_app_export_transcript` | **format** | txt / md / html / docx / pdf / csv / srt / vtt / json. The app's save panel handles the destination. |
| `openExportSheet` | — | Open the Export sheet on the loaded transcript. Replies `{open, spec}`; `PRECONDITION` when nothing is loaded. |
| `setExportSpec` | **spec** | Merge fields over the sheet's spec (`options` merges field by field, so `{"options":{"timestamps":true}}` keeps the rest). Naming `format` moves the spec to that format's style; naming `style` alone picks that style's first format. Replies `{spec}`. |
| `exportWithSpec` | **spec**, **path** | Write the loaded transcript straight to `path` with that spec — no save panel. Replies `{path, format}`. |
| `exportAudio` | **entryID**, **path** | Copy that entry's stored audio or video to `path`, byte for byte — no save panel. Replies `{path}`. |
| `setExportPresets` | **presets** | Replace the saved export presets with an array of `ExportPreset` objects. Built-ins are kept and re-stamped. Replies `{exportPresets}`. |
| `sendEntry` | **entryID**, **destinationID** | Send a library entry to one Send To destination. Replies `{outcome}`: `delivered` carries `destinationName` and the note `path`, `queued` the `attempt` and `nextAt`, `skipped` the `reason`. |
| `listDeliveries` | **entryID** | The delivery receipts stored in that entry's manifest (`destinationID`, `destinationName`, `deliveredAt`, `location`). |
| `setDestinations` | **destinations** | Replace the Send To list with an array of `{kind, config}` envelopes. In test mode a config may carry `vaultPath` instead of `vaultBookmark` and the app makes the bookmark for it. Replies `{destinations}`. |
| `setAIServices` | **services** | Replace the configured AI services with an array of `{id, kind, name, endpoint, model}` rows (`kind` is `openAI`, `anthropic`, `groq`, `cerebras`, `ollama` or `custom`). In test mode a row may carry an `apiKey`, which goes to the in-memory key store. A row that sends transcripts off this Mac (every kind except an `ollama` or `custom` row on a loopback address) is refused with `PRECONDITION` in every mode until the notice has been accepted by picking the service once in Settings → AI Services (in test mode, `setSetting remoteAIAcknowledged true`). Replies `{aiServices}` — the key is never echoed. |
| `setLanguageModelSelection` | **selection** | Replace the per-task model selection: `{"choices": {"summary": {"kind": "ollama", "endpoint": "http://127.0.0.1:11434", "model": "llama3.2:3b"}}}`. Tasks are `summary`, `cardMetadata`, `chat`, `prompts`, `dictationCleanup`; a kind this build doesn't know reads as on device. A remote choice is refused with `PRECONDITION` in every mode until the notice has been accepted, as for `setAIServices`. Replies `{languageModelSelection}`. |
| `assignSpeaker` | **speakerLabel**, **personName** | Assign a speaker label in the open transcript to a person, creating them when the name is new. Every segment (and word) carrying the label takes the person's name. Replies `{speakerLabel, person, speakerAssignments}`. A blank name, a label the transcript doesn't carry, or no open transcript is refused. |
| `listPeople` | — | The people directory (`id`, `name`, `usageCount`, `colorIndex`), most used first. |
| `listFolders` | — | The library folders, picked up from disk first as an activation does, each before its subfolders: `id`, `name`, `parentID`, `path` ("Clients/Acme"), `count` (transcripts in it and below), `color`, `symbol` and `pinned`. |
| `createFolder` | **name**, parentID | Create a folder at the top level or inside `parentID`; replies `{id, name, folders}` once it is on disk. A name a sibling already has is refused. One undo step. |
| `renameFolder` | **id**, **name** | Rename a folder as the inline field does. Replies `{renamed, alert, folders}`: `renamed` is false and `alert` is set when a sibling has the name. |
| `moveFolder` | **id**, parentID | Move a folder and its subfolders under `parentID`, or to the top level without one. Refused onto itself or a descendant, and onto a parent with a folder of that name. Replies `{moved, alert, folders}`. |
| `deleteFolder` | **id**, confirm | Delete a folder and its subfolders; no transcript is deleted, they are unfiled. `confirm` false (the default) does what the menu does and raises the alert when the folders hold transcripts, which `pendingFolderDelete` in the reply and in `getState` describes; `confirm` true deletes at once and drops an alert still asking about the folder it removed. |
| `browseFolder` | **id** | Show a folder's page, as its sidebar row or shelf card does: its own transcripts, with its subfolders as cards above them. Replies `{route, folderFilter}`. |
| `moveEntriesToFolder` | **ids**, folderID | File entries in a folder as a drop on its row does, or unfile them with no `folderID`. One undo step. |
| `styleFolder` | **id**, color, symbol | Set a folder's colour (`blue`, `teal`, `green`, `yellow`, `orange`, `red`, `pink`, `purple`, `graphite`) and SF Symbol as the Edit Folder sheet does; an omitted field clears it. One undo step. Replies `{folders}`. |
| `pinFolder` | **id**, pinned | Pin a folder to the front of the Library's folder shelf, or unpin it with `pinned` false. Replies `{folders, shelf}`, `shelf` being the shelf's folder ids in order. |
| `openFolderEditor` | id | Test mode only: open a folder's Edit Folder sheet; no `id` closes it. |
| `openFolderMove` | **entryID** | Test mode only: open the Move to Folder popover on an entry's folder chip in a library list; the row has to be on screen. |
| `beginFolderRename` | **id** | Test mode only: open the folder's name for editing in the sidebar; a subfolder, which has no sidebar row, opens its Edit Folder sheet. |
| `undo` | — | Test mode only: Edit > Undo on the main window's undo manager. Replies `{undone}`, the action's name, empty when there was nothing to undo. |
| `redo` | — | Test mode only: Edit > Redo on the main window's undo manager. Replies `{redone}`, empty when there was nothing to redo. |
| `getEditState` | — | Test mode only: `{selectedEntryID, currentTime, isPlaying, currentSegmentID, currentWordID, undoName, redoName, savePending}` for the main window. |
| `setPersonFilter` | personID | Filter the library list to one person, the way a PEOPLE sidebar row does; omit the id or pass null to clear it. Replies `{personFilter, entryCount}`. |
| `testAIService` | **id** | Ask one configured service a one-line question, with a 20 s ceiling. Replies `{ok, message, ms}`: `message` is the reply, or the error when `ok` is false. |
| `installMockDestination` | name, autoSend, categories, failuresBeforeSuccess | Test mode: add a destination that records what it is handed and writes nothing. Replies `{installed, destinationID}`. |
| `setDestinationSecret` | **reference**, **value** | Test mode: store a destination secret (a webhook header value, a Notion secret or an Obsidian REST key) in the in-memory store under the `secretRef` a destination's config names. |
| `openDestinationEditor` | kind or destinationID | Test mode: open a Send To editor (a blank one for `kind`, or the one for `destinationID`) in the Send To pane, which has to be on screen (`setRoute settings`, `openSettings {pane:"sendTo"}`). |
| `readMockDeliveries` | — | Test mode: `{deliveries, receipts}` — what the mock destinations were handed (`entryID`, `title`, `category`, `segmentCount`, `markdownBytes`, `favorites`) and the receipts they gave back. |
| `getSettings` | — | The bridge-readable defaults, plus `watchedFolders`: each folder's `id`, `path`, `unavailable`, `summary` (the line under its name in Settings, or `null`) and `options` (`autoTranscribe`, `includeSubfolders`, `saveToLibrary`, `exportPresetIDs`, `exportTo` as `nextToFile` or `autoExportFolder`). `setSetting` also writes `autoExportRecording`, `autoExportSummary` and `autoExportDocument`. It never writes `removesTranscribedAudio` (Settings ▸ General ▸ Keep only the transcript): only that switch turns it on, after its question, and a settings file doesn't carry it either. |
| `addWatchedFolder` | **path** | Test mode: Watched Folders' Add Folder with the folder panel answered by `path`; the folder is watched from then on. Replies `{folders, error}`: the watched paths, and the pane's error line when the add was refused (a file, a folder already watched). |
| `setWatchedFolderOptions` | **id**, autoTranscribe, includeSubfolders, saveToLibrary, exportPresetIDs, exportTo, libraryFolderID, transcriptionServiceID, exportRecording, exportSummary | Test mode: set the given fields of one watched folder's options, as the Options sheet does; a change of `includeSubfolders` restarts that folder's watcher alone. Replies `{id, options}`. `libraryFolderID` is the library folder new transcripts are filed in (null clears it); `getSettings.watchedFolders[].options` reports it. `transcriptionServiceID` is the id of an AI service that transcribes, which the folder's new files are sent to (null keeps them on this Mac). `exportRecording: true` copies each new file to the Auto-Export folder, which Settings' Also Export the Recording does for takes only. `exportSummary` true or false writes the summaries of this folder's files to the Auto-Export folder or not, whenever they are made; null follows Settings. Both need the transcript saved to the library and an Auto-Export folder. |
| `openWatchedFolderOptions` | id | Test mode: open one watched folder's Options sheet in the Watched Folders pane, which has to be on screen (`setRoute settings`, `openSettings {pane:"watchedFolders"}`); no `id` closes it. Replies `{open}`. |
| `queueFolderChoice` | **path** | Test mode: queue the folder the next folder panel returns (Add Folder, Re-Add, or the Auto-Export folder's Choose…). |
| `queueInputFiles` | **paths** | Test mode: queue the files the next open panel returns, such as the video Burn Subtitles into Video asks for. Replies `{queued}`. |
| `burnSubtitles` | **video**, **output** | Test mode: burn the open transcript into `video`, writing `output`, as the Burn sheet's Choose Video… does with both panels answered. Replies `{started}`; follow the job in `getState.burn`. |
| `cancelBurn` | — | Test mode: the burn strip's Cancel. Replies `{burn}`. |
| `exportDiagnostics` | path | Render the diagnostics report and write it. With `path` (an absolute file path whose folder already exists), writes there directly and opens no panel. Without it: test mode queues the destination with `queueSaveDestination` first; outside test mode this is `PRECONDITION`, since the bridge never opens a save panel on the user's screen. Returns `{path}`. A dismissed panel, a relative or missing-folder `path`, or the outside-test-mode refusal are all `PRECONDITION`; a failed write is `INTERNAL`. |
| `parola_app_dismiss_error` | — | Clear a failed phase (equivalent to clicking "Try again"). |
| `answerAutomationConsent` | **allow** | Test mode: answer the question that asks to allow automation to record or use files, the way its buttons do, and close it. `true` is Allow Until Quit, `false` is Don't Allow. Replies `{answered}`; `answered` is false when no question is up. See [Asking first](#asking-first). |
| `waitForAutomationConsent` | timeoutMs | Put up the question that asks to allow automation to record or use files, or join the one already up, and wait for the answer, touching no file. `timeoutMs` is 120 000 by default and 600 000 (ten minutes) at most. Replies `{answer, asking}`: `answer` is `allowed`, `denied` or `timedOut`, and `asking` says whether the question is still up. See [Asking first](#asking-first). |
| `pressNoticeAction` | **actionID** | Test mode: press a button under the page, the way a click does. `getState.exportNotice` carries `tone` (`success`, `info` or `failure`) and `actions`, each `{id, title}`; so do `getState.takeSavedNotice` (Summarize, Copy, Dismiss) and `getState.arrivalNotice` (Open, Open Queue, Stop, Retry, Reveal or Dismiss, as the toast draws them; its `state` is `queued` for a watched file held in the Queue and `exported` for one only exported). Pass that `id`. Replies `{pressed, notice, takeSavedNotice, arrivalNotice}`, and after Copy `copied` with the text, which goes to a pasteboard of the bridge's own and never to the clipboard. `pressed: false` when nothing drawn has that button: while the Stage holds a take and draws none, or for the saved take's toast away from its take. |
| `parola_app_screenshot` | path | Capture the main window to PNG via ScreenCaptureKit (needs Screen Recording permission). `path` is a bare filename stored under `Caches/Parola/Screenshots`. |
| `parola_app_list_windows` | — | Visible NSWindows: title, size, key/main flags. A transcript window carries the entry's title, so a driver can find it. The main window reads "Recording — Parola" while a take runs, and "Parola" otherwise. |
| `listClickable` | — | Test mode: every control with an accessibility identifier, as `{id, role, label}`, read from Parola's own accessibility tree. `PERMISSION` unless Parola holds the Accessibility grant. |
| `clickElement` | **id** | Test mode: press the control whose accessibility identifier is `id`, one of those `listClickable` returns. Needs the Accessibility grant too. Replies `{pressed, id}`; `NOT_FOUND` for an id nothing carries. |
| `translateTranscript` | **language** | Translate the loaded transcript into that language code and store the result, keeping a translation into another language beside it; a language already kept is shown again as it was. Uses whichever translator is installed (`installMockTranslator` in test mode). Replies `{translated, targetLanguage, segmentCount, provider}`, or `{translated: false, reason}` when the run failed or was refused. |
| `removeTranslation` | — | Drop the translation shown on the loaded transcript; the one shown before it, if kept, takes its place. Replies `{removed}`. |
| `installMockTranslator` | **mode**, map, delayMs, pairsNeedDownload | Test mode: install a translator that never touches the Translation framework. `mode` is `reverseWords` or `map`; `map` is source text → translated text for the `map` mode; `delayMs` holds each batch. With `pairsNeedDownload: true` automatic translation treats every language pair as not downloaded, so a new transcript gets the Download notice instead of a translation. Replies `{installed, mode, mapCount, delayMs, pairsNeedDownload}`. Clear it with `clearMocks` scope `translator`. |
| `installMockSpeakerRelabeler` | failure | Test mode: Detect Speakers Again labels the lines `SPEAKER_00`, `SPEAKER_01`, … in turn, as many as the sheet asks for (two by default), instead of running the diarizer. With `failure` every run fails with that message. `clearMocks` removes it. |
| `readAloud` | source, entryID, fromSegment | Start reading an entry aloud, replacing any reading. `source` is `transcript` (default), `summary` or `translation`; `entryID` defaults to the open entry; `fromSegment` starts a transcript reading at that segment. Replies `{started: true}`, or `{started: false, reason}` where `reason` is `blocked` (with `blockedReason` `take`, `dictation` or `captions`), `noTranscript`, `unknownEntry`, `nothingToRead`, `needsVoice` (the chooser opened: a saved voice is gone, or a neural pack offers the language) `noVoice` (no voice reads the language; state `noVoice`, chooser open in its no-voice state) or `introduction` (the introduction is showing). With only Apple voices and nothing saved it reads with `apple:auto`. |
| `pauseReading` | — | Pause the reading the way the toolbar button does. Replies `{state}`. |
| `resumeReading` | — | Resume a paused reading. Replies `{resumed: true, state}`, or `{resumed: false, reason, state}` where `reason` is `blocked` (with `blockedReason`, while a take, dictation or live captions block reading) or `nothingToResume` (idle, preparing, reading or failed). |
| `skipReading` | **by** | `1` plays the next sentence, `-1` goes back (the current sentence restarts once more than 1.5 s of it has played). Replies `{state}`. |
| `setReadingSpeed` | **rate** | One of 0.75, 1, 1.25, 1.5, 2; saved as the `readAloudRate` setting, which `setSetting` also writes. Replies `{speed}`. |
| `stopReading` | — | Stop and clear the reading. Replies `{stopped}`. |
| `scrollTranscript` | **to**, asUser | Test mode: scroll the open transcript to `top` or `bottom`. With `asUser: true` it counts as a user scroll (the reading stops following and the Back to reading pill shows); without it the scroll is one the app makes itself and following carries on. Replies `{requested, asUser}`. |
| `listVoices` | **language** | The voices that read a language, as `{language, voices, saved, neural}` (`neural` lists the neural voices on offer, shaped like `getState.readAloud.offers`): `apple:auto` first, then each installed Apple voice in ranking order as `{voiceID, name, quality, personal, usable}`; `usable: false` marks one that can't read aloud. `saved` is the language's saved VoiceID or `null`. |
| `chooseVoice` | **language**, **voiceID** | Save a voice for a language, as Use does in the chooser; if the chooser is open for that language, its parked reading starts. A reading in progress in that language switches to the voice at the next sentence, and a failed one retries from its failed sentence with it. Replies `{saved: true, voiceID}`, or `{saved: false, reason: voiceUnavailable}` for a voice that isn't installed for the language. |
| `previewVoice` | **voiceID**, language | Play the sample sentence in a voice, pausing a running reading (`paused` by `user`) as the chooser's Preview does. `language` defaults to the open chooser's, then the reading's, then `en`. Replies `{started}`; during a take, dictation or live captions `{started: false, reason: blocked, blockedReason}`. |
| `waitForReadingState` | **state**, pausedBy, unitIndex, timeoutMs | Resolve once the reading is in `idle`, `preparing`, `reading`, `paused`, `waiting`, `failed` or `noVoice`. With `paused`, `pausedBy` narrows it to `user`, `take`, `dictation`, `captions`, `media`, `sleep`, `sessionInactive` or `outputChanged`; `unitIndex` also waits for the reading to reach that sentence. Replies `{matched, observed, readAloud}`. |
| `installMockVoice` | msPerUnit, failAtUnit, languages, unusable | Test mode: read with a silent voice whose every sentence plays for `msPerUnit` (default 300) through the offline output, so no sound reaches a device. `failAtUnit` makes that sentence fail before any audio and the reading end in `failed`. Without it a test-mode reading still uses the silent voice, for `en`, `it`, `fr`, `de`, `es`, `pt`, `nl`, `ja` and `zh`; any other language ends in `noVoice`. `languages` replaces that list with the base languages given, so a language outside it has no voice. Each mock language has two Apple-style voices, `com.parola.mock.<language>.premium` and `.compact`; `unusable` names mock voice identifiers marked unable to read aloud. Replies `{installed, msPerUnit, failAtUnit, languages, unusable}`. Clear it with `clearMocks` scope `speech`. A `--test-mode --real-voices` launch reads with the Mac's own voices and the voices downloaded into `--models` instead, through the same silent output; `installMockVoice` then refuses. |
| `downloadVoice` | **voiceID**, language | Start downloading a neural voice's pack, as the card's Download does: the voice becomes the language's pending voice, and a reading parked behind the chooser starts with the Apple voice. `language` defaults to the open chooser's or the reading's. Replies `{result}`: `started`, `needsAcknowledgement` (the Supertonic licence sheet opened), `busy` (another voice is downloading) or `unavailable` (managed Mac, already installed, or the pack has no renderer yet). |
| `cancelVoiceDownload` | — | Cancel the voice download in flight, as the card's Cancel does. Replies `{cancelled}`. |
| `answerVoiceAcknowledgement` | **accept** | Test mode: answer the Supertonic licence sheet (a client never accepts a licence for the user outside test mode). `true` remembers the answer (`readAloudSupertonicAcknowledged`) and starts the download; `false` downloads nothing. Replies `{answered}`. |
| `deleteVoice` | **pack** | Delete a downloaded voice pack (outside test mode this acts on the real store, as `downloadModel` and `deleteModel` do; so does `downloadVoice`), as Delete in Settings does; a reading with that pack stops first. Replies `{deleted}`. |
| `waitForVoiceDownload` | timeoutMs | Resolve once no voice download is running. Replies `{matched, observed, readAloud}`. |
| `configureMockVoiceDownload` | durationMs, mode, failAt, speedFactor | Test mode: set how the mock voice store downloads. `durationMs` is the whole download (default 2000); `mode` is `succeed`, `failAt` (fails once progress reaches `failAt`, 0 to 1) or `notEnoughSpace` (refuses before any progress). `speedFactor` is what the speed check of a pack with a speed limit (Pocket French, limit 0.9) measures after the download; above the limit the pack stays installed and its card says it is too slow, with Test Again. Nothing touches the disk. `clearMocks` scope `speech` resets it. |
| `openAppWindow` | **window** | Test mode: open the `about`, `acknowledgements` or `miniPlayer` window (the last as View ▸ Show Mini Player does; it floats above other apps' windows). Replies `{opened}`; `PRECONDITION` before a window scene has appeared. |
| `closeAppWindow` | **window** | Test mode: close that window as its close button does. Replies `{closed}`, the number of windows closed. |
| `installMockVoicePack` | **pack** | Test mode: mark a neural voice pack (`supertonic-3`, `pocket-tts-italian`, …) as installed, so its voices count as usable and a reading with one routes to that engine, read by the silent mock voice. Replies `{installed, pack, installedPacks}`; an id that isn't a neural pack is refused. Clear it with `clearMocks` scope `speech`. |
| `nowPlaying` | command | Test mode: what Now Playing shows, the reading's or a transcript player's (whichever holds the keys), as `{published, source, title, isPlaying, unitIndex, unitCount, elapsed, duration, withdrawCount}`; `source` is `reading` or `transcript`, the unit fields come with a reading and `elapsed`/`duration` with a transcript. `command` (`play`, `pause`, `toggle`, `next`, `previous`) is sent the way the play/pause key, AirPods or Control Center send it, and `handled` says how the holder answered: `success`, `commandFailed` (refused while a take, dictation or live captions run, and for 2 s after) or `noItem` (nothing published, so the key would go to another app). |
| `setSegmentFavorite` | **segmentID**, **isFavorite** | Star or unstar one segment of the loaded transcript, the way the card's star does. Replies `{applied, segmentID, isFavorite}`, or `{applied: false, reason}` when no entry is selected. Unstarring the last favorite also turns the Favorites-only filter off. |
| `getTips` | — | Test mode: the one-time tips' ledger, `{showTips, suppressed, seen, lastShown, firstDay}`: the Show tips switch, whether this launch shows none (a test-mode launch shows tips only when given `--show-tips`), the tips shown or settled, when the last one came up and the day the first window opened (seconds since 1970, or `null`). A tip comes up only while its window is in front, never on the first day and at most one a day. |
| `showTipsAgain` | — | Test mode: Settings ▸ General ▸ Show Tips Again. Replies `getTips`' state. |
| `setTranscriptPaneMode` | **mode** | Switch the transcript column between `transcript`, `summary` and `chat`, the way ⌥⌘1/2/3 do. A mode the transcript or the AI feature can't support is ignored. Replies `{mode}` with the mode that landed. |
| `setSummaryOptions` | **options** | Merge fields over the saved summary options and persist the result (`{"options": {"length": "short"}}`). Replies `{summaryOptions}`. |
| `generateCardMetadata` | **id**, force | Write the AI title and one-line summary for a library entry. Needs the AI feature, and the `generateCardMetadata` setting unless `force: true` — which is Regenerate title and summary in the inspector's Details, the one path that ignores the toggle. It asks for new wording and, like the button, does nothing while that entry's title and summary are being written (`{generated: false, reason}`). Replies `{generated, aiTitle, shortSummary}`, or `{generated: false, reason}`. |
| `toggleInspector` | — | Toggle the transcript inspector, the same way ⌘⇧I does. Below ~1050 pt of window the pane folds the inspector away, and this is the only way to bring it back. The inspector has no tabs: `setSetting inspectorDetailsExpanded true` and `setSetting inspectorInsightsExpanded true` open its Details and Insights rows, and `getSettings` reads both. |
| `setWindowFrame` | x, y, w, h | Move and resize the main window; the reply carries the frame that landed after the window's minimum size clamped it. AX resize is refused on ad-hoc-signed builds, so layout checks go through here. |
| `enterFullscreenVideo` | x, y, w, h | Play the main window's video full screen, as View ▸ Enter Full Screen Video does. Test mode only: with `w` and `h` it opens as a plain window at that frame instead (no Space of its own, so it can sit off the main screen for a timed run). Replies `getState.fullscreenVideo`: `{shown, fullScreen, windowNumber, controlsShown, captionsShown, badge}`, `badge` being the text of the badge on screen, or `null`. |
| `setPlayback` | seconds, playing | Test mode: seek the main window's player, then play or pause it. Replies `{playing, seconds}`. |
| `addFlagAtPlayhead` | — | Test mode: add a flag where the main window's player stands, as M and Playback ▸ Add Flag do; full screen shows its badge. Replies `{flag, flags, fullscreenVideo}`; `flag` is `null` when the open transcript can't take one. |
| `copyTimestamp` | **what**, segmentID | Test mode: what Transcript ▸ Copy Time (`playhead`), Playback ▸ Copy Flags as Timestamps (`flags`) or a line's Copy Timestamp (`segment`, with `segmentID`) copies, written to a pasteboard of its own and never the general one. Replies `{text, fullscreenVideo}`; `text` is `null` when the command would copy nothing. |
| `exitFullscreenVideo` | — | Leave the full-screen video, as Esc does; the main window keeps the playhead. |
| `showIntroduction` | — | Restart the first-run introduction, the way Help ▸ Show Introduction does. Works in test mode too, even without `--show-introduction`. |
| `introductionNext` | — | Move on to the next introduction scene; stops on the last one. On the engine scene it commits the chosen engine first, the way the Continue pill does. |
| `introductionBack` | — | Move back a scene; stops on the first one. |
| `introductionSkip` | — | Leave the introduction and mark it seen. There is no separate finish command: this is also how the last scene ends. |
| `introductionChooseEngine` | **id** | Pick one of the engine cards; the id comes from `engineChoices`. Nothing downloads until the introduction moves on. |

The five introduction commands and `getState.introduction` all reply `{visible, step, steps, engine, engineChoices}`.

`getState.recording` is the take the window shows, from its count-in until the next take starts, or `null` when there is none:
`{state, elapsed, startedAt, paused, markers, title, category, source, isStreaming, hasLiveText, livePreview, liveBehind, device, progress, stage, hasPartialText, macAudioStopped, failure, failedWhile}`.
`state` is one of `arming` / `recording` / `paused` / `finishing` / `transcribing` / `done` / `failed`; `elapsed` and
`markers` are seconds of the take; `startedAt` is seconds since 1970, `null` until the first audio; `device` names the
input a mic take listens on. While a file take transcribes, `progress` is its 0–1 fraction (`null` until the engine
reports one), and `stage` and `hasPartialText` mirror `phaseDetail`'s for its run; otherwise they read `null` and `false`.
A take cancelled while it finishes reads `transcribing` with `progress` `null` until its save lands, then `done`. Cut
short, a file take reads `failed` with Retry and a live take reads `done`; both save under a title ending
"(interrupted)". A take that recorded nothing reads `failed` with "Nothing was recorded."
`macAudioStopped` turns true once the take's Mac audio capture ends by itself: a meeting recording your microphone
goes on with it, and a take with nothing else recording stops and lands as Stop lands it.
`pillHidden` turns true once the pill's × puts it away for the take; the next take starts with it false.
`hasLiveText` is true while a Mac take shows its live transcript (system audio, a meeting or one app), `livePreview` for
a mic take on Parakeet that shows its words from a session beside its capture (the full pass at Stop still writes its
transcript), and `liveBehind` while that session has more than 20 s of heard audio it hasn't decoded. `getLiveTranscript` replies
`{lines: [{id, speaker, text, start, end}], partial, behind, panelShown, keepOnTop, pinned, desktopInFront, passes: [{entryID, state, fraction}]}`: the
live lines with the speakers they carry, the unsettled tail, and the full passes (`waiting`, `running` with a 0–1
`fraction`, `failed`) that will replace a landed take's live transcript. `panelShown` is true while the panel can be seen
on the active Space; unpinned it stays off full-screen Spaces and the pill stands in for it there. `pinned` is
`keepOnTop`, or the pin a take gets when its panel is opened where an unpinned one can't be seen; it ends with the take.
`desktopInFront` says, while a take runs unpinned, whether the Space in front on the panel's display is a desktop (an
unpinned panel only comes up on one), and is `null` otherwise. `listWindows` gives each window's `ignoresMouseEvents`
and `movableByBackground`. `setLiveTranscriptPanel {on}` shows or hides the
floating panel. The `meetingLiveTranscript` and `liveTextModel` settings turn the live transcript on and pick its model.
The `recordingStopAction` setting (`transcribe` / `saveAudioOnly`) decides what Stop does with a take started from the app: with `saveAudioOnly` it saves the audio without words and opens the entry. `startRecording` always transcribes; `simulateHotkey` with `mic.start` starts the take the Record button starts.
`simulateMeetingCall {app}` (test mode) starts a call in that app the way the meeting detector does, which raises the call banner (`meetingDetectedApp`); without `app` it answers Not Now and forgets the call, so the Record menu stops offering it.
`failure` is the failed state's message, `null` unless `state` is `failed`. `failedWhile` says what the take was
doing when it failed — `starting` / `recording` / `transcribing` — or `null` while it hasn't failed.
`phase` reads `recording` whenever that take is arming, recording or paused. Neither its capture nor its transcription
moves the phase: a failure shows on its Stage as `recording.state` `failed` (and, when another page shows, as an
`exportNotice`), while `phase` stays on whatever the rest of the window shows, `ready` with an older transcript
included. Where a take lands is decided when its run ends, not at Stop: with its own Stage up it lands there and loads
its transcript; with another page, a newer take's Stage or no main window, it goes to the library with a toast and
loads nothing. To read a take back, keep its Stage up (`setRoute recording`), wait with `waitForRecordingState done`
(the transcript is loaded before the save marks the take done), then `getTranscript`. While a take captures, entries
open as usual, a file, link or batch handed over waits for it (a link replies `parked: true`), and `retranscribeEntry`
is `PRECONDITION`. While its run transcribes, links, drops and batches still wait behind it, but `transcribeFile` and
`retranscribeEntry` stop the run and save the take "(not transcribed)" with a notice, and `downloadModel` is
`PRECONDITION` whatever `phase` reads. `startRecording` stops the run as well and saves the take the same way, but
that take then waits to be transcribed: its notice says it is transcribed after the new take, and Parola runs it once no
take records or transcribes, no other run or full pass holds the session, Live Captions are off and no call is on.
Several wait in the order they were stopped, and one running when another take starts goes back to waiting. Transcribe
on the entry, a delete or a quit ends the wait; after a quit the entry stays "(not transcribed)" with its Transcribe.
While the Stage holds a take the window draws no notice or toast under it: `getState` still reports them, and they show
on the page after the Stage. A notice only true while the take records, like "Finish the recording first.", goes when
the take stops.
A file, link or captions run lands the same way: with its own page up it opens there; after an entry or a document was
opened, or another page shown, it goes to the library with a "Saved “<title>” to <page>" toast and Open, and loads nothing.
`transcribeFile`, `transcribeYouTube` and `fetchYouTubeSubs` bring that page up first, as a drop does, unless the Stage
holds a take.
`getState.takeSavedNotice` is the toast a take that landed on its own Stage leaves, `{title, category, entryID, actions}`
("Saved “Weekly sync” to Meetings", `meeting`); the window draws it only under that take's transcript and it is `null`
anywhere else; once seen it goes when another page or entry opens. `getState.arrivalNotice` is the toast for a take, a run or a watched file that landed
or failed out of sight, `{title, state, origin, entryID, reason, actions}` with `state` one of `saved` / `running` /
`failed` / `paused` / `unsaved` and `origin` one of `take` / `run` / `watchedFolder`; each is `null` when it isn't up.
`getState.linkPage` is `{shown, link, alreadyInLibrary}`: the link page the Library's search field shows once it holds a link Parola can fetch, and the ids of the entries already made from it, newest first. The `search` command with a link as `query` brings the page up.

`getState.noticesWaitForStage` is true while the Stage holds a take and so draws none of them.

`getState.burn` is the subtitle burn running beside the phase, `{state, progress, output}` with `state` one of
`running` / `finished` / `failed` (a failed one adds `message`), or `null` when there is none.
`getState.exportPresets` carries the whole preset library (`{id, name, spec, isBuiltIn}` each) and
`getState.exportSpec` the sheet's current spec, or `null` while the sheet is shut.
`getState.translation` is `{targetLanguage, segmentCount, inProgress, provider}` for a translated transcript and
`null` otherwise. A run in flight wins over a translation already stored: it reports the target it is heading for,
`segmentCount` as the segments sent so far and `inProgress: true`, so a script can wait on a first translation.
`getState.translationSideBySide` is the two-column preference.
`setSetting` writes the Translate new transcripts settings: `autoTranslate`, `autoTranslateTarget` (a language code), `autoTranslateTakes` (a comma list of `files`, `meetings`, `recordings`, `watchedFolders`, `batch`) and `autoTranslateEngine` (`apple` or `ai`).
`getState.readAloud` is `{state, pausedBy, source, entryID, unitIndex, unitCount, language, voiceID, engine, speed, voicePrompt, pendingVoices, voiceDownload, offers, controlVisible, activityHeld, blockedReason, isFollowing, highlight}`: `engine` is the engine reading it (`apple`, `supertonic`, `pocket`); `isFollowing` is whether the transcript keeps the sentence being read in view (on when a reading starts, off after a user scroll or when the entry is left and come back to); `highlight` is `{entryID, spans: [{segmentID, location, length, inTranslation}]}` for the sentence being heard, or `null` (summary readings, idle); `controlVisible` is whether the toolbar's Now Reading item shows (any state but idle or no voice, and no take runs; it doesn't know whether the main window is open); `activityHeld` is whether the reading holds its `.userInitiated` activity (while preparing, reading or waiting on a slow voice; released on pause, stop, failure and quit); `voicePrompt` is `{language, state, origin}` while the chooser is open (`state` `choose` or `noVoice`, `origin` `main` or `entryWindow`), else `null`; `state` as `waitForReadingState` takes it, `pausedBy` set only while paused, `source` one of `transcript` / `summary` / `translation`, and the item fields `null` while nothing is being read. `pendingVoices` maps a language to the voice downloading for it (reading stays on Apple until it lands); `voiceDownload` is `{pack, voiceID, progress, failures, acknowledgement, acknowledged, downloadsAllowed, installed}` (`pack` is `null` when idle; `failures` maps a pack to `cancelled`, `failed` or `notEnoughSpace`); `offers` maps each language in play (chooser, reading, saved or pending) to its neural voices `{voiceID, name, pack, engine, installed, recommended, default}`. `blockedReason` is `take`, `dictation`, `captions` or `null`, whether or not a reading exists. `listMocks.speech` is the mock voice, `{installed, msPerUnit, failAtUnit, languages, unusable, installedPacks, downloadMs, downloadStarts}`.
`getState.favoriteSegments` lists the starred segment ids of the open entry and `getState.favoritesOnly` says whether the transcript is filtered to them.
`getState.models.resident` lists the model names held in memory: the streaming cache's loaded models and the model the file and dictation sessions have loaded. Sorted, empty when nothing is loaded. Only the streaming cache follows `setStreamingIdleTimeout`; the sessions unload on their own 600 s wait. The reply awaits those caches and sessions, so a poll while a session is busy can take a moment.
`getState.transcriptPaneMode` is which of `transcript` / `summary` / `chat` the column is showing.
`getState.summaryOptions` is the saved summary options as `setSummaryOptions` takes them, and `getState.autostartSummary` whether a finished transcription summarises itself.
`getState.aiServices` lists the configured AI services (`id`, `kind`, `name`, `model`, `endpoint`, `hasKey`) — the API key itself is never returned by any command, and never reaches the diagnostics export.
`getState.languageModelSelection` is the per-task selection as `setLanguageModelSelection` takes it, and `getState.remoteAIAcknowledged` says whether the one-time "transcripts leave this Mac" notice has been accepted (`setSetting remoteAIAcknowledged true` skips the sheet in a script, in test mode only: outside it the setting is refused with `PRECONDITION` and nothing is stored). Until the notice is accepted a task whose pick is remote runs on device, however the pick got there.
`getState.automationConsent` is `{state, asking}`: `state` is `askFirst`, `allowed` or `denied`, or `notAsked` in a test-mode launch that wasn't given `--ask-automation-consent`; `asking` is true while the question is on screen.
`getState.folderFilter` is the folder the Library page shows (null when none), `getState.folders` the list as `listFolders` returns it, and `getState.pendingFolderDelete` the folder delete waiting on its alert (null when none). `listEntries` carries each entry's `folder` id, null when unfiled.

`getState.people` is the people directory as `listPeople` returns it, `getState.speakerAssignments` the open entry's label → person id map (empty for a transcript that isn't in the library), `getState.personFilter` the person the library list is filtered to, and `getState.showMostUsedPeople` whether the PEOPLE sidebar section shows (`setSetting showMostUsedPeople false` hides it).
`getState.retranscribing` is true while a re-run started by `retranscribeEntry` or the Language and Model menus in the inspector's Details is going; poll it to wait one out, since a second `retranscribeEntry` is refused until it settles. A re-run that fails while its entry is open leaves `phase` `ready` on the entry and says why in `getState.exportNotice` (`tone` `failure`); a model that has to be downloaded again, or an entry no longer open, still makes `phase` `failed`.
`getState.liveCaptionsTranslateTarget` is what the captions translate into: empty (off), `whisper-en` (Whisper's own English) or a language code that Apple Translation does on this Mac, a line at a time once it is confirmed (`setSetting liveCaptionsTranslateTarget it` sets it; a pair whose pack isn't installed is only chosen from the menu, which downloads it). In test mode the translation is `installMockTranslator`'s, and without one the lines stay as spoken. `getLiveCaptionsState` also carries `translateTarget` and `translationNote` (a line the translator couldn't do), and its `confirmedLines` hold the translation where there is one. `parola_app_set_translate` is the file transcription switch, not the captions'.

`getState.appVisibilityMode` is where Parola shows itself — `dockAndMenuBar` (the default), `menuBarOnly` (no Dock icon, no ⌘-Tab) or `dockOnly` (no menu bar item); `setSetting appVisibilityMode menuBarOnly` applies it live, and `showMenuBarExtra` follows it rather than being set on its own.
`getState.playSoundWhenFinished` says whether a finished transcription rings the system Glass sound — once per single-file run, once per batch run, once per re-run, and never for an import.
`getState.notifyWhenFinished` and `getState.notifyWhenFinishedMinutes` say whether a run that finishes while Parola is in the background posts a notification, and how long a single run's audio must be for it (0, 1, 5, 15 or 30 minutes; a batch always posts once). `setSetting` writes both. Test mode never reaches the system notification center, so nothing shows.
A running take shows in the menu bar (● and its time, with Stop, Pause, Add Marker, Discard… and Show Recording) and, while Parola isn't the active app, in a floating pill; `setSetting showRecordingStatusItem false` and `setSetting showRecordingPill false` turn each one off live, and `getSettings` reads both.
`getState.destinations` lists the Send To destinations in order (`id`, `kind`, `name`, `isEnabled`, `autoSend`, `categories`); a
kind this build cannot run comes back with the kind it was stored as and `isEnabled: false`.
`visible` says whether the introduction is on screen; `step` is the scene showing now and `steps` the order this
deployment walks, drawn from `hello`, `transcribe`, `features`, `engine`, `ready`. The `engine` step is present
only when `engineChoices` is non-empty; otherwise it is left out of `steps` and the reply's `engine` field is
`null`. `engine` is the ringed card: an explicit `introductionChooseEngine`, or the app's current model when
that is one of `engineChoices` and nothing has been clicked yet — never a fallback to the first choice, since
Continue only ever commits an explicit pick. `engineChoices` lists the ids the engine scene offers.
`setSetting introductionComplete false` brings a finished introduction back once `showIntroduction` has run at least once this session (it lifts the test-mode suppression for the rest of the process); before that, the flag changes but nothing appears.
In test mode the Transcribe scene's demo clip plays at volume 0 whatever the mute chip shows, so sandbox and scenario runs stay silent.

Rows named without the `parola_app_` prefix are raw bridge commands, called through `parola_app_dispatch`.

`getStateRevision` returns a counter that rises after each bridge command that changes app state, and `waitForRevision` waits for it to reach a value. A change made in Parola's own window doesn't move it, so read `getState` for what the window shows.

### Settings + library

| Tool | Args | What it does |
|---|---|---|
| `parola_app_get_settings` | — | All UserDefaults-backed settings: theme, model, language, streaming, diarize, wordTimestamps, dictation, meeting detector. |
| `parola_app_set_setting` | **key**, **value** | Writes one setting through the path its Settings control takes, so that control's own effect runs and nothing else reloads. The value has to match the setting's type (a boolean, an integer, a number, a string, or one of the setting's choices). Anything else, `null` included, gets INVALID_ARGS and stores nothing. `parola_app_get_settings` lists the writable keys. `automationBridgeEnabled` is refused, since the bridge can't switch itself off: Settings → MCP & Automation does (in a test-mode launch the bridge belongs to the launch, and that toggle neither stops nor starts it). `remoteAIAcknowledged` is writable in test mode only. |
| `setInputDevice` | uid | Puts a microphone first in the order takes try, as the menu bar's Microphone menu does: an input device's UID, or an empty or absent `uid` to empty the order, so takes use the system default. It reads CoreAudio's input list off the main thread first, and a UID that isn't on it is `INVALID_ARGS`. Replies `{uid, devices}`, each device with `uid`, `name` and `isDefault`. `inputDeviceUID` itself isn't a `setSetting` key. |
| `parola_app_open_settings` | pane | Open the Settings window via the standard `showSettingsWindow:` selector, on `pane` when given (a pane id such as `general`, `dictation` or `localModels`). A pane this deployment hides isn't focused, and the reply says `visible: false`. An unknown pane is `INVALID_ARGS`. |
| `parola_app_close_settings` | — | Close any open Settings window. |
| `parola_app_search` | **query**, limit | Full-text search across the library; polls until the 200 ms debounce settles. |
| `parola_app_list_deleted_entries` | limit | Recently Deleted entries with id, title, category, deletedAt. |
| `selectDeletedEntries` | ids | Select rows on the Recently Deleted page, the way a click would; omit `ids` to clear. Ids the page isn't showing are ignored. Replies `{selected, ids}`. |
| `getDuplicateImport` | — | The "Already in your library" sheet: whether it is open, the entry it matched, and how many files the last batch import skipped. |
| `listShortcuts` | — | The shortcut buttons the sidebar tiles and the Library row share, in order (id, kind, title, help, available), with `inSidebar`, `libraryPage`, `showsInSidebar`, `showsOnLibraryPage`, `sidebarVisible`, `collapsed` and the installed `meetingApps`. |
| `runShortcut` | `id` | Presses a shortcut button by the id `listShortcuts` reports. Replies `{ran, phase}`; `ran` is false when it can't run now (a take is up). A Record <app> whose app is closed fails the phase with "Open <app> first." and starts nothing. |
| `setShortcuts` | `inSidebar?`, `libraryPage?`, `collapsed?`, `ids?` | Test mode. Sets where the shortcuts show and, with `ids` (a kind such as `microphone`, or `app.<bundleID>`), the list itself. |
| `resolveDuplicateImport` | **choice**, remember | Press `openExisting`, `transcribeAgain` or `dismiss` (the sheet's Cancel). `remember: true` ticks the sheet's checkbox first, so the choice becomes the `duplicateImportPolicy` setting (`alwaysAsk` / `transcribeAgain` / `openExisting`, also writable with `setSetting`). Replies `{choice, duplicateImportPolicy}`. |
| `parola_app_restore_entry` | **id** | Move an entry back from Recently Deleted. |
| `parola_app_purge_entry` | **id** | Permanently delete from Recently Deleted. |

### Prompts + batch + files

| Tool | Args | What it does |
|---|---|---|
| `parola_app_list_prompts` | — | Built-in + user prompts: Cleanup, Translate, Professional tone, Bullet points, Action items, plus any user-added. |
| `parola_app_run_prompt` | **name** or **id** | Run a prompt against the current transcript, on the model picked for prompts. |
| `parola_app_get_prompt_output` | — | Latest `{promptName, text}` or null. |
| `parola_app_transcribe_file` | **path**, translate | Drop-equivalent: transcribe a file by absolute path. |
| `parola_app_start_batch` | **paths**, language, model, exportFormats, exportDir | Queue files the way the drop zone's Add to Queue half does: a file that isn't audio or video is refused with the "Parola skipped" notice, and one the library already holds is skipped and counted (`getDuplicateImport.batchDuplicatesSkipped`) unless the duplicate policy is Transcribe it again. Opens the Queue, unless a take is recording or its Stage is showing. The other four arguments apply to the files of this call alone and leave the settings as they are: `language` is a code the language picker lists, or `auto` (or an empty string) for Auto; `model` is the id of a model installed on this Mac; `exportFormats` lists format ids (`txt`, `srt`, `vtt`, `json`, `jsonl`, `md`, `html`, `csv`, `tsv`, `docx`, `pdf`, `fcpxml`, `lrc`, `dote`, `avid`) written in place of the Queue's export selection, each with its format preset as Settings keeps it, and an empty list writes none; `exportDir` is the absolute path of the folder the exports go to in place of beside each file, made by the first export if it isn't there. The auto-export rules still apply. A file queued with any of them runs on this Mac whatever service is picked for files, its Queue row shows its language and exports beside its model, and it keeps them across a quit. A value Parola doesn't take is `INVALID_ARGS`, its message lists what it takes, and nothing is queued. |
| `parola_app_add_batch_files` | **paths**, language, model, exportFormats, exportDir | Append more files to the existing batch, through the same intake as `startBatch`, with the same choices for the files of this call. Opens the Queue, unless a take is recording or its Stage is showing. |
| `dropFiles` | **paths**, half, confirmLarge | Routes files through the split drop zone: `now` transcribes, `queue` enqueues. A drop yielding more than 200 files waits on a prompt: the reply's `awaitingConfirmation` says so, and `confirmLarge: true` answers Add Files. The reply's `route` is the page on screen after the drop: `queue` once the files join a batch (a take that is recording, or its Stage, keeps the page), `transcript` when a file starts on its own. |
| `resolveLargeDrop` | **choice** | Answers the large-drop prompt: `add` queues the files, `cancel` drops them. `getState.pendingLargeDropCount` shows what is waiting. |
| `previewDropZone` | payload, count, half | Test mode only: shapes the drop overlay without a drag so it can be captured. |
| `parola_app_clear_batch` | — | Cancel and remove all queued jobs. |
| `parola_app_select_batch_job` | **id** | Open a finished job's transcript, as its Open button does: its library entry, or its own copy while the save is in flight. Replies once the entry has loaded. |
| `parola_app_get_batch_jobs` | — | All jobs: id, file, status (pending/transcribing/done/failed/cancelled), progress, stage, error. `stage` names the running job's step as `phaseDetail.stage` does (`preparingAudio`, `transcribing`, `checkingLanguages`, `detectingSpeakers`), and is `null` until the engine reports one and for every job that isn't running. `progress` goes back to 0 when the stage turns `checkingLanguages`: from there it is the check's own. `model` is the model the file runs on in place of the default, `null` for the default; `service` is the name of the online service in AI Services the file's audio is sent to, as the row's cloud tag shows it, and `online` is `true` for such a row; a row that runs on this Mac has `service` `null` and `online` `false`, and so does one whose service is gone from AI Services or no longer allowed, since it runs on this Mac; `language` (`auto` for Auto), `exportFormats` and `exportDir` are the choices it was queued with over the bridge, each `null` when it follows the settings. `elapsedSeconds` is how long a running job has run, and `remainingSeconds` about how long it has left, worked out from the fraction done the way the transcribing page reckons a single file: once the decode has run 25 s, and 1.5 times the longest wait between two updates, the rate over the whole decode gives the rest, plus 3 % of the run for the checks after it. A check starts an estimate of its own. `remainingSeconds` is `null` until there is an estimate, while speakers are detected, and for a file whose length Parola can't read, which reports no progress. `tookSeconds` is how long a job that is done or failed ran. All three are whole seconds, `null` where they don't apply, and a job restored after a quit has none until it starts again. |
| `parola_app_summarize_latest_entry` | options | Run the summarizer against the most recent library entry, on the model picked for summaries. `options` merges `SummaryOptions` fields over the saved ones for this run only. |
| `parola_app_reveal_cache_directory` | — | Open Finder showing the model cache directory. |

## Workflow

1. Run a Debug build of Parola.app (Xcode → Run, or `open` the binary in `~/Library/Developer/Xcode/DerivedData/.../Parola.app`). Look for `[ParolaAutomationServer] listening on 127.0.0.1:<port>` in stderr.
2. Point your MCP client at `parola-mcp` ([mcp.md](mcp.md) has the setup; for Claude Code that is a `.mcp.json` at the repo root). For ad-hoc testing, run `parola-mcp` directly over stdio.
3. Call `parola_app_dispatch` with `{ "command": "ping" }` first. If it returns `pong`, the rest works.

`scripts/scenarios.sh` drives the same bridge without a build of your own. It builds the app, launches it against a throwaway library, defaults domain and home directory under `/tmp`, runs `ScenarioTests` against that instance, and kills only the process it launched — a Parola you already have open is left alone, and the scenarios never see your real library. Add `--keep` after the mode to leave the sandbox behind; the script prints where it is. `--mock` also gets a throwaway models folder and downloads nothing. `--real` drives the live pipeline, so it reads the models folder you already use: nothing there is deleted, but a missing tiny model is downloaded into it. Its library, defaults suite and home are isolated like every other run's.

End-to-end example. Transcribe a YouTube URL and read the result back:

```text
parola_select_model       { "name": "openai_whisper-large-v3_turbo" }
parola_app_dispatch       { "command": "setLanguage", "args": { "code": "" } }   # auto-detect
parola_transcribe_youtube { "url": "https://www.youtube.com/watch?v=..." }
parola_wait_for_phase     { "phase": "ready", "timeoutMs": 120000 }
parola_app_dispatch       { "command": "getTranscript" }
```

## From a shell

`parola app` sends one command to the running app and prints the reply as JSON on stdout:

```sh
parola app ping
parola app listEntries '{"limit": 5}'
echo '{"name": "openai_whisper-tiny"}' | parola app selectModel
parola app --list
```

The arguments are a JSON object after the command, or on stdin when stdin is a pipe or a file, or when the argument is `-`. When the app refuses, its code and message go to stderr and the exit status is 1. The same happens when the bridge can't be reached, and then the message says whether Parola isn't running or its bridge is off. `--list` prints the commands this launch serves, each with a one-line summary where one is known.

`parola app transcribe` queues files with `startBatch` and, with `--wait`, follows them to the end:

```sh
parola app transcribe week1.m4a week2.m4a -l en -f srt -f txt --output-dir ~/Transcripts --wait
```

`--language`, `--model`, `--format` (once per format) and `--output-dir` go out as `startBatch`'s `language`, `model`, `exportFormats` and `exportDir`, so they apply to these files only. An older Parola ignores arguments it doesn't know. `parola app transcribe` tells the two apart by whether `_handshake` lists `waitForAutomationConsent`, which arrived in the same release, and sends an older one the paths alone, with a note.

With `--wait` it first calls `waitForAutomationConsent` for up to ten minutes; an older Parola gets `startBatch` again each time its own 25 s wait runs out. Then it reads `getBatchJobs` once a second and shows the progress `parola transcribe` shows: a bar in a terminal, a line at every 10 % in a log or a pipe, and NDJSON events under `--mcp`. The bar adds the time left when the app reports `remainingSeconds`. A job counts as done once its library entry and its exports have landed, since the app marks it done before it saves it.

A file whose row names an online service starts with that name, as in `▶ a.wav · Work OpenAI`. At the end stdout gets a JSON array with one object per file: `file`, `status`, and the job's `id`, `entryID`, `exported`, `exportFailures`, `error`, `tookSeconds` and `service` where they apply. The exit status is 1 when a job failed, was cancelled or left the queue, or when Parola queued none of the files. A file the library already holds is skipped, as the Queue skips it, with `status` `skipped`. While a take records, or one file is transcribed with the Queue stopped, Parola holds new files until it ends: they read `held` without `--wait`, and `--wait` waits for them. Ctrl-C stops following and leaves the files in the queue.

## Asking first

A program running as your macOS user can read `~/Library/Caches/Parola/bridge.token`, so it can drive the bridge with Parola's own grants: the microphone, Mac and app audio, and the folders Parola can open. Before the bridge records or touches a file the caller names, Parola asks the person at the Mac, once per launch.

Thirteen commands ask:

| Asks to | Commands |
|---|---|
| Record audio | `startRecording`, `startDictation`, `toggleLiveCaptions` while captions are off, `setLiveCaptionsSource` while captions are on, and `runShortcut` for Record Microphone, Record System Audio, a `Record <app>` shortcut, or Live Captions while captions are off |
| Read live captions | `getLiveCaptionsState`, whenever its reply would carry caption text (`partial`, `confirmedLines` or `displayedText` not empty). Nothing saves captions, so this is the one way another program could read what the microphone or a meeting app is saying while you run them |
| Use a file | `transcribeFile`, `startBatch`, `addBatchFiles`, `dropFiles`, `exportWithSpec`, `exportAudio`, `exportDiagnostics` with a `path`, and `sendEntry` to an Obsidian folder (the folder its bookmark points at; the destination's `vaultPath` only when the bookmark no longer resolves) |

`startBatch` and `addBatchFiles` name their first path in the question. Their `exportDir` raises no question of its own: one answer covers every file and folder until Parola quits.

The question comes after the arguments are checked and before the command runs, and before any check that the file exists, so it can't be used to probe a folder. Nothing asks for settings, AI services or the Send To list (a program can write those into Parola's defaults directly), for a delivery that only goes over the network (webhook, Obsidian REST, Notion), for anything that stays inside the library, or for stopping a capture.

The first request that needs an answer puts an alert on screen: "Allow automation to record and use files?" Parola comes forward and the alert is a sheet on its main window, else on another titled window, else an app-modal alert. Don't Allow is the first button and the default, so a Return meant for another app can't approve it. Allow Until Quit is disabled for its first second on screen.

- **Allow Until Quit** lets that request and every later one run until Parola quits.
- **Don't Allow** refuses the request with `PERMISSION` ("The user didn't allow automation to record or use files. Ask Again in Settings → MCP & Automation lets Parola ask them again."). Later requests get the same answer without a new question, until Parola quits or the person picks Ask Again.
- Requests that arrive while the alert is up wait for the same answer and don't bring Parola forward again.
- A request waits 25 s at most. If nobody has answered by then it fails with `TIMEOUT` ("Parola is asking the user to allow automation to record or use files, and the question is still up. Call waitForAutomationConsent to wait for the answer, then send this request again.") and the alert stays up, so the call can be repeated once the person has answered.
- `waitForAutomationConsent` waits for the answer without a request of its own, for up to ten minutes. It puts up the same alert the first request would, worded for no file in particular ("A program using Parola's automation bridge wants to record audio and use files."), or waits on the one already up. An answer already given comes back at once and asks nothing. When its time runs out it replies `timedOut` and the alert stays up. A client that queues files sends it first, or after a `TIMEOUT`, and sends its request once the answer is `allowed`.
- Stopping the bridge closes the alert, refuses the requests waiting on it with `PERMISSION`, and goes back to asking.

The answer is kept in memory only. Settings → MCP & Automation shows it in the "Recording and files" row, with Revoke after an Allow and Ask Again after a Don't Allow. Nothing over the bridge can give the answer: `answerAutomationConsent` is a test-mode command, and a Release build has no test mode.

In test mode nothing asks unless the launch passes `--ask-automation-consent`, and `waitForAutomationConsent` replies `allowed` at once. A test-mode launch never brings Parola forward for the question and never runs an app-modal alert: with a window to hang it on the question is a sheet, and with none `getState.automationConsent.asking` is true with no alert on screen until `answerAutomationConsent` answers it or the 25 s limit runs out.

## Adding a new command

1. Add an `AutomationCommand` to the matching list in `ParolaApp/ParolaApp/Bridge/Commands/` (name, area, `kind`, declared args, handler). Declared args are validated before the handler runs. `kind` is `.sync` for a read, `.mutating` for a command that changes app state (the revision counter rises after it), `.async` for one that waits on work or writes a file and leaves app state alone, and `.waiter` for a `wait…` command, which stops when its client goes away.
2. That's enough: the command is callable through `parola_app_dispatch` and shows up in `_handshake`. A command only a harness may run (it installs a mock, simulates input, resets state, presses a control or acts on a take) takes `area: .test`. The server then refuses it outside test mode in one place and leaves it out of a normal launch's `_handshake`, so its handler carries no test-mode check of its own. Checks on one argument stay in the handler.
   A command that records audio, reads live captions or reads or writes a path the caller names also sets `asksFirst`: a closure that returns the `AutomationConsent.Reason` (`.audio`, `.captions` or `.file(path)`) for the arguments it was given, or `nil` when that call needs no question. `dispatch` asks after validation and before the handler. Tests inject their own asker and clock (`model.automationConsent.asker`, `AppBootstrap(clock:)`) and call `dispatch`.
3. If it's common enough to deserve a listed schema, promote it with a `TypedTool` entry in `TypedToolRegistry.swift`.

If validation or the handler throws, the MCP client surfaces the structured error as an `isError` content block.

## Why not Accessibility or XCUITest

AX scripting needs Accessibility permission and breaks when SwiftUI rearranges views. The bridge reads the same `AppModel` the views read from, so identifier drift doesn't matter.

XCUITest spins up a fresh app each run. The bridge talks to the live process, which is useful when reproducing a bug that needed manual setup.

For CI-friendly regression coverage, XCUITest is the right layer. For driving the live app from an MCP client while you watch, the bridge is.

## Caveats

The bridge ships in Release too, but stays off unless `automationBridgeEnabled` is set — it defaults on in Debug and off in Release, so notarised binaries aren't remote-controlled out of the box. That default is not a defence against a program on the same Mac: it can write Parola's defaults and switch the bridge on.

The caller the bridge has to withstand is a program running as your macOS user that holds none of Parola's grants (microphone, Mac and app audio, Accessibility, Desktop and Documents). It can read `bridge.token`, run the signed `parola` binary with its own pipes, write Parola's defaults and launch Parola with any arguments. A stricter token, a check of the client's signature and "off by default" all fail against it. Two things hold. The first is the question under [Asking first](#asking-first): only the person at the Mac can answer it, and the answer lives in memory. The second is that test mode exists in Debug builds only: a Release build ignores `--test-mode` and every flag that goes with it, so a program can't relaunch a notarised Parola into test mode to reach the test-only commands or to answer the question itself.

TCP loopback is bound with `acceptLocalOnly = true`, so anyone on this machine can connect to it. If you don't trust your local user, don't run Debug builds with the bridge.

Each command that reaches the bridge is logged to `~/Library/Caches/Parola/automation-audit-<pid>-<start>.jsonl` (rotated at 5 MB, kept for 7 days): its id, name, result and each argument's name with its kind and size (`"string(42)"`, `"array(3)"`, `"bool"`), never the value. A key, a prompt or a path sent over the bridge doesn't reach the file.

The bridge holds a weak reference to `AppModel`. When the app quits, the listener stops and the port file goes stale. `BridgeClient` reads the file fresh on every call, so it picks up a relaunched app on a new port without any restart on the MCP side.
