# MCP server

Parola ships a Model Context Protocol server, so Claude or any other MCP
client can transcribe files and drive the running app.

The transport is line-delimited JSON-RPC 2.0 over stdin and stdout. Only
protocol messages go to stdout; logs and anything an engine prints go to
stderr. Start it with:

```sh
parola mcp
```

`parola-mcp` is a separate binary that runs the same server. It exists for
client configs written before the subcommand landed; new setups should use
`parola mcp`.

The release app bundles both binaries at `Parola.app/Contents/Helpers/`. To
build them from source instead:

```sh
cd ParolaCore
swift build          # .build/debug/parola, .build/debug/parola-mcp
```

Connected programs read transcripts as they are. "Hide personal data" in
Parola's settings doesn't apply to them or to the `parola` command.

## Setup

Once a program is connected, ask it in plain words: "transcribe
~/Recordings/standup.m4a as SRT next to the file". The engine runs on your Mac, and
a program that shows progress gets it while the model runs.

### From Settings

Settings ▸ MCP & Automation connects Claude Code, Cursor and Codex for you. Pick
the program and click Connect. Start the program again if it was open.

| Program | How the entry gets there | File |
|---|---|---|
| Claude Code | `claude mcp add --scope user`, so it works in every project | `~/.claude.json` |
| Cursor | Parola edits the file and changes nothing but its own entry | `~/.cursor/mcp.json` |
| Codex | `codex mcp add` | `~/.codex/config.toml` |

- Before each change Parola puts a copy of the file beside it, named like
  `mcp.json.parola-20261223-101500-000`, and keeps the last three. A copy holds
  whatever the file held, keys included, and only you can read it.
- Remove takes the entry out again and leaves the rest.
- If there is already a `parola` entry that starts something else, is switched off
  or has options such as `--allow`, Settings shows it and offers Replace. Parola
  never replaces or removes it on its own. Replace drops what the old entry had,
  the folders of `--allow` included. The copy from before a Replace ends in
  `-replaced`, and Parola never deletes it.
- A `~/.cursor/mcp.json` that is a link, or that Parola can't read as JSON, is
  left alone. Comments and trailing commas are fine.
- A Parola opened from its disk image or another volume doesn't offer Connect. Move
  it to Applications first.
- `claude` and `codex` are looked for in `~/.local/bin`, Homebrew's folders and the
  usual npm ones. If yours is somewhere else, or you set `CLAUDE_CONFIG_DIR` or
  `CODEX_HOME` in your shell, use the commands below.

No MCP tool and no bridge command can connect or remove a program.

### Claude Code

```sh
claude mcp add --scope user parola -- /Applications/Parola.app/Contents/Helpers/parola mcp
```

`--scope user` makes it work in every project, as Connect does. Without it the entry
counts only for the project you are in, and Settings doesn't show it.

If `parola` is on your `PATH` (for example a source build you symlinked), a
bare `parola mcp` works too:

```sh
claude mcp add --scope user parola -- parola mcp
```

With a source build that isn't on your `PATH`, give the absolute path of
`ParolaCore/.build/debug/parola` instead.

To reach the app's bundled CLI as a bare `parola`, click Install beside Terminal
command in Settings ▸ MCP & Automation. It writes `~/.local/bin/parola`, a small
script that runs `exec /Applications/Parola.app/Contents/Helpers/parola "$@"`,
and says whether `~/.local/bin` is on your `PATH`; it doesn't edit your shell's
startup files. Remove takes the script away again. Use a wrapper like this (or a
shell alias for your own terminal) rather than a symlink: a symlinked binary
keeps its own compiled-model cache, so it compiles every model again the first
time it loads it.

### Claude Desktop

Edit `~/Library/Application Support/Claude/claude_desktop_config.json`:

```json
{
  "mcpServers": {
    "parola": {
      "command": "/Applications/Parola.app/Contents/Helpers/parola",
      "args": ["mcp"]
    }
  }
}
```

The path must be absolute. A GUI app doesn't inherit the `PATH` from your
shell, so a bare `parola` won't resolve. Restart Claude Desktop after saving.

### Cursor

Add this to `~/.cursor/mcp.json`, or to `.cursor/mcp.json` in one project, and
restart Cursor:

```json
{
  "mcpServers": {
    "parola": {
      "type": "stdio",
      "command": "/Applications/Parola.app/Contents/Helpers/parola",
      "args": ["mcp"]
    }
  }
}
```

### Codex

```sh
codex mcp add parola -- /Applications/Parola.app/Contents/Helpers/parola mcp
```

Or add the table yourself at the end of `~/.codex/config.toml`. Codex reads TOML,
so the JSON block above doesn't work there:

```toml
[mcp_servers.parola]
command = "/Applications/Parola.app/Contents/Helpers/parola"
args = ["mcp"]
```

Codex gives a tool call 60 seconds unless the table says otherwise. For long
recordings add a higher limit, such as `tool_timeout_sec = 3600`.

### Keeping the server inside chosen folders

An MCP client acts on text it reads, and some of that text comes from strangers.
`--allow <folder>` limits which files a misled client can reach through Parola.
Repeat it for more folders:

```json
{
  "mcpServers": {
    "parola": {
      "command": "/Applications/Parola.app/Contents/Helpers/parola",
      "args": ["mcp", "--allow", "/Users/you/Recordings", "--allow", "/Users/you/Transcripts"]
    }
  }
}
```

In Codex's table that is
`args = ["mcp", "--allow", "/Users/you/Recordings", "--allow", "/Users/you/Transcripts"]`.

Every file or folder a tool is given must then be inside one of them: `path`,
each of `tracks`, `output_path`, and the `path`, `paths` and `exportDir` of the
app tools. Paths must be absolute. Links are followed before the check, so a
link inside a folder that leads out of it is refused, and the app gets the path
the links lead to. A refused call fails with an error that lists the allowed
folders.

- `parola_app_dispatch` is off, because it takes any command and the paths in it
  can't be checked.
- `parola_transcribe_file`, `parola_start_batch` and `parola_add_batch_files`
  take files only, not a folder of them.
- A folder that doesn't exist stops the server at launch, with a message on
  stderr.
- The tools that [change an entry or a word](#changing-an-entry-or-a-word) and
  `parola_select_model` are off. Add `--allow-edits` to turn them on; it does nothing without `--allow`.
- Deleting an entry or a model and changing a setting stay off with
  `--allow-edits` too, also under the older `parola_app_*` names, which are still
  callable though `tools/list` leaves them out.
- Parola's own folders are not affected, nor are links to web pages, though the app
  [asks](test-bridge.md#asking-first) before it opens an unfamiliar one. New
  recordings still reach the library: `save` copies one in, and
  `parola_screenshot` writes to Parola's cache.

Without `--allow` the tools take any path. `parola-mcp` doesn't have the option
and refuses to start with it; use `parola mcp`.

### Other clients

Any MCP-capable client works the same way: run `parola mcp` as a stdio server.
The server negotiates protocol versions `2024-11-05`, `2025-03-26`, and
`2025-06-18`, and answers `initialize`, `tools/list`, `tools/call`, `ping`, and
`shutdown`.

## Tools

Two groups. Engine tools run in the server process and need nothing else
installed. App tools talk to a running Parola.app over a local bridge.

### Engine tools

| Tool | What it does |
|---|---|
| `parola_transcribe` | Transcribe an audio or video file on device. See the reference below. |
| `parola_list_models` | The model catalog by category, with `[x]` on the installed ones. Model folders added in the app or with `parola models add` come last, under Added by you. |
| `parola_list_engines` | Registered engines and whether each supports `translate` and `prompt`. |
| `parola_search_library` | Full-text search over stored transcripts. Returns entry ids with a score, the time of the first hit in the recording (absent for a title-only match), a snippet and the folder an entry is filed in. Every word must appear, ignoring case and accents. See [Searching](#parola_search_library) below. Args: `query`, `limit`, `folder`. |
| `parola_list_recent` | Titles of the most recent stored transcripts, each with its folder when it is filed in one. Args: `limit`, `folder`. |
| `parola_get_chapters_and_flags` | A stored transcript's chapters (`id`, `title`, `start` in seconds) and flags (`id`, `time` in seconds, optional `label`) as JSON, each in time order. Chapters are the ones the transcript shows, whether the AI or the user made them. Args: `id`. |
| `parola_read_entry` | A stored transcript whole: its title, the day it was recorded, then one line per segment with its start time and speaker. Args: `id`. |
| `parola_ask_library` | Ask a question across stored transcripts and get an answer from the on-device model, each claim cited as `[n]`, with the sources listed after it. See [Asking the library](#parola_ask_library) below. Args: `question`, and at most one scope: `ids`, `folder`, `person`, or `after` and `before`. |
| `parola_library_stats` | What the library adds up to: transcripts, audio, words, time spent transcribing, coverage, and a per-model table with each model's speed. Entries in Recently Deleted are left out. The word total is partial on bundles written before word counts existed, so `wordsCountedFor` says how many entries it covers. No arguments. |
| `parola_list_words` | The Words list as JSON, in the order it runs: `id`, `heard`, `written`, `appliesTo` (`dictation`, `transcripts` or `both`), `enabled`, `starred`, `regex` and how many times it was `used`. No arguments. |
| `parola_summarize` | Transcribe a file, then summarise it with the on-device LLM: a short summary followed by its chapters. Args: `path`, optional `model`, `language`. |
| `parola_open_app` | Launch Parola.app and wait for its bridge. Args: `timeoutMs`, `bundleID` (`app.parola.ParolaApp`, the default, or `app.parola.ParolaApp.dev`; no other app opens). |

### App tools

`parola_select_model`, `parola_transcribe_file`, `parola_transcribe_youtube`,
`parola_load_entry`, `parola_rename_entry`, `parola_set_entry_labels`,
`parola_move_entry`, `parola_add_entry_note`, `parola_add_word`,
`parola_remove_word`, `parola_start_batch`, `parola_add_batch_files`,
`parola_run_prompt`, `parola_get_state`, `parola_get_state_revision`,
`parola_get_accessibility_tree`, `parola_screenshot`, `parola_wait_for_phase`,
`parola_wait_for_batch_job`, `parola_wait_for_revision`,
`parola_start_dictation`, `parola_stop_dictation`, `parola_export_transcript`,
`parola_open_settings`, `parola_reset_test_state`.

`parola_app_dispatch` forwards any bridge command that has no typed tool, unless
the server runs with [`--allow`](#keeping-the-server-inside-chosen-folders). Call
it with `{"command": "_handshake"}` for the commands this Parola serves; a normal
launch leaves out the test-only ones.

A wait tool called without `timeoutMs` sends the default its description names:
10 s for `parola_wait_for_phase`, 30 s for `parola_wait_for_batch_job`, 10 s for
`parola_wait_for_revision`. `parola-mcp` keeps the connection open for the wait
plus 5 s. A `wait…` command sent through `parola_app_dispatch` without
`timeoutMs` runs to the app's own default, so the connection stays open up to
ten minutes. Cancelling a wait in the client closes the connection, and Parola
stops the wait.

`parola_get_state_revision` and `parola_wait_for_revision` read a counter that
rises after each bridge command that changes app state. A change made in
Parola's own window doesn't move it.

App tools that record audio, read live captions, open or save a file you name, open an unfamiliar link, send transcripts to a new place or delete something for good (`parola_start_dictation`, `parola_transcribe_file`, `parola_start_batch`, `parola_add_batch_files`, and the `parola_app_*` or `parola_app_dispatch` calls for `startRecording`, `exportWithSpec`, `setDestinations`, `purgeEntry` and the like) ask you in Parola first. The first one in a launch puts an alert in front of you: Allow Until Quit lets that call and every later one through until Parola quits, and Don't Allow refuses them until it does or until you pick Ask Again in Settings → MCP & Automation. Unfamiliar links and new places have a question and an answer of their own, and so has deleting for good, so allowing files doesn't allow them. A link to a plain page on YouTube or another well-known site needs no answer. A call that waits more than 25 s for that answer fails with a timeout and the alert stays up; `parola_app_dispatch` with `{"command": "waitForAutomationConsent", "args": {"timeoutMs": 600000}}` puts the alert up, or waits on the one already up, for up to ten minutes and says whether you allowed it. [test-bridge.md](test-bridge.md#asking-first) lists the commands that ask.

These fail with a clean error when the app isn't running. Call
`parola_open_app` first; it launches the app and blocks until the bridge
answers. The wire protocol and the bridge's own gating live in
[test-bridge.md](test-bridge.md).

From a shell, `parola app` sends the same bridge commands without an MCP
client, and `parola app transcribe` queues files in the app and follows them;
see [test-bridge.md](test-bridge.md#from-a-shell).

### Hints

`tools/list` gives each tool the MCP `annotations` a client can use to decide
when to ask you first. `readOnlyHint` is true for tools that change nothing.
`destructiveHint` is true for those that can delete or replace a file, a
library entry, its title or labels, or a word, such as `parola_transcribe` with
`overwrite`. `openWorldHint` is
true for those that can use the network, which includes downloading a model the
first time it is needed.

### Changing an entry or a word

These go through the running app, which holds the library and the Words list, so
its window shows the change at once and nothing a person is typing is lost. They
stay inside Parola, so they don't ask first. With
[`--allow`](#keeping-the-server-inside-chosen-folders) they are off unless the
server also has `--allow-edits`; `parola_list_words` works either way.

| Tool | Arguments | What it does |
|---|---|---|
| `parola_rename_entry` | `id`, `title` | Gives the entry a title. The reply has `previousTitle`. |
| `parola_set_entry_labels` | `id`, `labels`, `keepExisting` | Leaves the entry with exactly these labels; `[]` clears them. With `keepExisting: true` they are added to the ones it has. The reply has `previousLabels`. |
| `parola_move_entry` | `id`, `folder` | Files the entry in an existing folder, given as a path such as `Clients/Acme`; `""` takes it out of its folder. The reply has `previousFolder`. |
| `parola_add_entry_note` | `id`, `text`, `time` | Adds one line to the entry's notes, at `time` in whole seconds from the start (0 when left out). The lines already there stay. |
| `parola_add_word` | `heard`, `written`, `appliesTo` | Adds a word, for `dictation`, `transcripts` or `both` (the default). One already there, switched on and used everywhere you ask, is left as it is, with `added: false`. |
| `parola_remove_word` | `id` | Removes the word `parola_list_words` gives that id. The reply has it as it was. |

Each call changes one entry or one word, and none deletes a recording. In Parola,
Edit ▸ Undo takes back a title, labels or a move. A call is refused, and changes
nothing, when:

- no entry or word has that `id` (`NOT_FOUND`);
- the entry is in Recently Deleted, or its audio is being trimmed (`PRECONDITION`);
- the heard text is in Words already with another written form, switched off or
  used in fewer places (`PRECONDITION`): the message has its id, so remove it
  first;
- the folder doesn't exist, `time` is past the end of the recording, or a text is
  blank, has a line break or a control character, or is too long: 200 characters
  for a title, a label or either side of a word, 2,000 for a note
  (`INVALID_ARGS`).

## parola_search_library

`query` is a string of words, quoted phrases and tokens, the same one Parola's search field takes.

- **Words.** Every word outside quotes must appear in the title, the transcript, the summary, the notes or the speakers' names, and a word matches any word that starts with it. Case and accents don't matter: `perche` finds `perché`. When no recording holds every word, the ones holding some of them come back, and the reply says so.
- **Phrases.** Words in double quotes, such as `"weekly sync"`, must appear together, in order, in the title or the transcript.
- **Tokens.** A token narrows the search. Token names are English; a value with spaces goes in quotes, as in `person:"Anna Moretti"`. A prefix is enough for `person`, `folder` and `label`, and a prefix that fits several people means any of them.

| Token | Narrows to |
|---|---|
| `in:titles`, `in:transcripts` | Matches in the title only, or in the transcript only. |
| `person:Anna` | Recordings where that person is assigned to a speaker. |
| `folder:Clients` | That folder and its subfolders. A path such as `folder:Clients/Acme` names one folder. |
| `label:Work` | Recordings with that label. |
| `lang:it` | Recordings in that language. |
| `after:2026-10-01`, `before:2026-10-31` | Recordings made on or after, or on or before, that day. Relative values count back from today: `7d`, `2w`, `3m`, `1y`. |

An unknown `key:value`, or a token with an empty or unreadable value, is searched as plain text. The `folder` argument keeps to exactly the folder at that path and its subfolders, where a `folder:` token also matches others of that name. `person:` reads the people directory the server was started with.

## parola_transcribe

| Argument | Type | Meaning |
|---|---|---|
| `path` | string | Absolute path to the audio or video file. Required unless `tracks` is given. |
| `tracks` | array | Instead of `path`: a conversation recorded with one file per speaker, as 2 to 8 objects `{"path": …, "speaker": …}`. See below. |
| `model` | string | Variant id from `parola_list_models`. Defaults to the recommended model. |
| `language` | string | Two-letter code (`en`, `it`, …). Omit to auto-detect. |
| `format` | string | `txt` (default), `md`, `srt`, `vtt`, `json`. |
| `translate` | bool | Translate the speech to English instead of writing down what was said. Only engines whose `parola_list_engines` row reads `translate=true` accept it. |
| `initial_prompt` | string | Words or proper nouns to bias decoding toward. Whisper truncates it internally to about 111 tokens, so keep it short. |
| `output_path` | string | Absolute path to write the transcript to. Missing parent directories are created. A path that is already taken, or that nothing can be written to, is refused before the audio is touched. |
| `overwrite` | bool | Replace the file at `output_path` if there is one. Off by default. |
| `save` | bool | Also store the transcript in Parola's library. The entry keeps a copy of the source file. On the command line this is `parola transcribe --save-to-library`. Left out, Keep transcripts in the Library in Settings ▸ MCP & Automation decides, which is off until you turn it on and saves no file twice. |
| `folder` | string | With `save`, the library folder to file the entry in, as a path such as `Clients/Acme`. The folder must exist; folders are made in the app. |
| `skip_duplicates` | bool | Return the existing entry's details instead of transcribing when the library already holds this exact file. Off by default. |

An example call:

```json
{
  "jsonrpc": "2.0",
  "id": 4,
  "method": "tools/call",
  "params": {
    "name": "parola_transcribe",
    "arguments": {
      "path": "/Users/you/Recordings/standup.m4a",
      "model": "openai_whisper-large-v3_turbo",
      "language": "en",
      "format": "srt",
      "output_path": "/Users/you/Recordings/standup.srt",
      "initial_prompt": "Parola, WhisperKit, Parakeet"
    }
  }
}
```

Without `output_path` the result is the whole transcript in the chosen format.
With it, the file is written and the result carries a short report instead:

```
Wrote srt to /Users/you/Recordings/standup.srt
42 segments, 00:07:31

Preview:
1
00:00:00,000 --> 00:00:04,120
Morning, everyone.
```

The preview stops at 500 characters. A two-hour recording stays out of the
client's context that way. A file with no speech in it reports that instead of
a preview.

An existing file at `output_path` is an error, and so is a link, whatever it
points to. Pass `overwrite: true` to replace it. A file that appears there while
the run is going is left alone too: the transcript comes back in the result with
the reason next to it. The same happens when the write fails for another reason,
such as a full disk or a folder that went away.

Parola knows a file by the SHA-256 of its bytes, so a call on a recording the
library already holds gets an extra text block saying which entry it is and when
it was made. The run still happens; `skip_duplicates: true` returns that block on
its own and transcribes nothing.

`save` adds a second text block naming the library entry, which
`parola_search_library` and `parola_list_recent` can then find. A `folder` path
files the entry in that library folder; `folder` on the two read tools narrows them to
that folder and its subfolders. An unknown or ambiguous path is an error that lists the
folders there are. The entry keeps
a copy of the source audio or video, so saving a 2 GB recording puts another
2 GB in the library. A failed save is reported in that block rather than
failing the call — the transcript itself is still returned.

### One file per speaker

A podcast or an interview recorded with a microphone per person can go in as
`tracks`, one object per file:

```json
"tracks": [
  { "path": "/Users/you/Episode 12/anna.wav", "speaker": "Anna" },
  { "path": "/Users/you/Episode 12/marco.wav", "speaker": "Marco" }
]
```

Each file is transcribed on its own, without speaker detection, and the result
is one transcript in time order where every line carries its file's speaker. A
`speaker` left out is the file's name without its extension; two tracks can't
share a name. The files have to start at the same moment, as a multi-track
recorder exports them; they may end at different times. Where one person's
voice leaks into another person's microphone, the line is written once, under
the louder microphone; two people talking over each other both keep their
lines. With `save`, the entry is titled after the folder the files share, or
the first file when they sit in different folders, and keeps a mix of all the
tracks as its audio rather than copies of the files. `skip_duplicates` doesn't
apply to tracks.

Every result also carries a block saying what the run cost:

```
Transcribed in 37 s (16× real time)
transcription_seconds: 37.00
speed_factor: 16.00
```

The two keys are always `%.2f` with a `.` decimal separator, whatever the
machine's locale. The block is absent when the run did not go through a file
transcription, and `speed_factor` is absent when the media duration is unknown,
so a parser has to treat both as optional.

## parola_ask_library

Parola searches the library for the question's words, takes the lines that
hold them with one line either side, and hands as many of those passages as
fit to Apple Intelligence on this Mac. Its window is small, so a question gets
a few passages, not whole recordings. The answer cites a passage after each
claim as `[n]`, and a `Sources:` list follows it:

```text
The launch moved to March [1], and the party is on Friday [2].

Sources:
[1] `3F2A…` Planning, at 12:30
[2] `9C41…` Team sync, at 04:05
```

Each source gives the entry id, its title and the time in the recording where
the passage starts; `parola_read_entry` reads the whole transcript.

Without a scope the whole library is searched. A scope is one of:

- `ids`: only these entries, in this order.
- `folder`: a folder path such as `Clients/Acme`, its subfolders included.
- `person`: a person's name as Parola's People list has it.
- `after` and `before`: days written as `YYYY-MM-DD`, both included; either
  one alone is fine.

When no recording holds any word of the question, a call without a scope gets
a short note and no model run. Inside a scope, the model goes through the
scope's newest 12 recordings instead, or the first 12 of `ids`. So does a
question made only of small words ("What did they say?"), and without a scope
it goes through the newest 12 of the library. What doesn't fit is left out
evenly from start to end, and the text then ends with `Read parts of 12
recordings.` or `Read parts of this recording.`

With a progress token the call reports `Searching the library`, then
`Answering`.

## Progress notifications

Transcription is slow enough that a client should show progress. The client
opts in per call by putting a token in `_meta`:

```json
{
  "jsonrpc": "2.0",
  "id": 4,
  "method": "tools/call",
  "params": {
    "name": "parola_transcribe",
    "arguments": { "path": "/Users/you/Recordings/standup.m4a" },
    "_meta": { "progressToken": 4 }
  }
}
```

The server then writes `notifications/progress` messages while the call runs,
echoing the token verbatim:

```json
{"jsonrpc":"2.0","method":"notifications/progress","params":{"progressToken":4,"progress":37,"total":100,"message":"Transcribing with openai_whisper-large-v3_turbo"}}
```

`progress` is a percent on a 0–100 scale and rises strictly. `message` names
the current stage: `Downloading <model>`, `Preparing audio`,
`Transcribing with <model>`, `Checking the endings`,
`Checking for other languages`, or `Detecting speakers`. When the run has to fetch a model first, that
download takes the leading 30 points and the numbers keep climbing into the
transcription. A Whisper run with no language set can check the file for
turns in another language after the decode; it keeps 90–99 for that check. The
five points before the check go to decoding the windows of closing lines once
more, so the transcription itself stops at 85, or at 94 when no language check
runs.

Every notification for a call is written before that call's response. A call
with no token gets no notifications. A cancelled call stops producing them.

Progress matters most on a call that has to fetch a Whisper or Parakeet model
first: that download runs for minutes on a large variant, and used to look like
the server had hung. Apple Speech, the default on macOS 26, is the exception.
Its locale assets are installed by the system, which reports nothing back, so
the first call with it sits at `Preparing audio` until they land — and
`parola_list_models` marks it `[x]` either way.

## Troubleshooting

**The first call takes forever.** It's fetching a model. With a Whisper or
Parakeet variant a `progressToken` shows the download climbing;
`parola_list_models` marks installed variants with `[x]` and anything else gets
fetched on demand. With Apple Speech there's nothing to show: macOS installs
its locale assets itself and reports no progress, and the row reads `[x]`
whether or not they're on disk.

**`parola mcp` isn't in `parola --help`.** The subcommand is gated on the
`automation` feature unit. A managed config whose `enabledFeatures` omits
`automation` hides it. See [deployment.md](deployment.md).

**`parola_summarize` answers "AI is disabled in this deployment."** Same
mechanism: `enabledFeatures` doesn't list `ai`. Every other tool keeps working.

**App tools say the bridge is unreachable.** Call `parola_open_app`. If it
still fails, the app is running with the automation bridge switched off —
[test-bridge.md](test-bridge.md) covers the setting.

**An app tool fails with `PERMISSION` or `TIMEOUT` and says the user didn't allow automation.** The tool records audio, reads live captions, uses a file or reaches a new place online, so Parola asks you first. `TIMEOUT` means the alert is still on screen: answer it in Parola and call the tool again. `PERMISSION` means it was answered Don't Allow, or the bridge was restarted while it was up. In Settings → MCP & Automation, Ask Again beside Recording and files, or beside New places online, lets Parola ask again. The answer lasts until Parola quits.

**The client shows no tools at all.** Run the server by hand and look at
stderr; it logs `parola-mcp listening on stdio` on startup. A crash on launch
usually means the binary path in the client config is stale.

**A call failed and stderr didn't say why.** The server records diagnostics
while it runs. `parola diagnostics` writes them out as a plain-text report —
structural facts only, no transcript text or paths — and prints its path;
`parola diagnostics --clear` deletes what was recorded, sparing a file a live process is still writing.
