# The `parola` command

The app carries the tool at `Parola.app/Contents/Helpers/parola`, beside `parola-mcp`. Settings ▸ MCP & Automation puts a `parola` command in your terminal's path. A Debug build from Xcode has neither; to build the tool on its own:

```sh
cd ParolaCore
swift build
.build/debug/parola --help
```

The examples below write `parola` for either one. To transcribe a file with a small model:

```sh
parola models download openai_whisper-tiny
parola transcribe audio.wav --model openai_whisper-tiny --language en
```

`parola --help` lists every subcommand. `transcribe` is the default; the others are `record`, `models`, `engines`, `library`, `ask`, `words`, `snippets`, `burn`, `bench`, `open`, `diagnostics`, `mcp` and `app`. `parola mcp` runs the MCP server: [mcp.md](mcp.md).

## Transcribe

A podcast or an interview recorded with one file per speaker comes out as one transcript with every line under its speaker:

```sh
parola transcribe anna.wav marco.wav --tracks --track-name Anna --track-name Marco
```

Without `--track-name`, each speaker is named after the file. The files have to start at the same moment.

Give a folder to transcribe the audio and video files directly in it, each transcript written beside its file. `--recursive` (`-r`) goes through the subfolders too, skipping hidden files, packages and linked folders. With `--output-dir` the transcripts go there instead, each at the same path it has in the folder:

```sh
parola transcribe ~/Recordings --recursive --output-dir ~/Transcripts -f srt
```

The export flags set what the Export window sets. `--style` picks transcript, subtitles or segments (its first format unless `-f` names another of its own), and `--timestamps`, `--end-timestamps`, `--milliseconds`, `--speaker-names`, `--caption-length`, `--html-theme`, `--grouping`, `--start-offset`, `--media-timecode`, `--frame-rate` and, with `--translate-to`, `--content` set the options. `--no-timestamps` and `--no-speaker-names` turn the first and the speaker names off. Each one left out keeps the format's usual output, and one the format doesn't read is refused:

```sh
parola transcribe talk.m4a -f srt --speaker-names --caption-length short -o talk.srt
parola transcribe talk.m4a --end-timestamps --grouping speaker-paragraphs
```

`--stream` shows the text on stderr while one file is decoded; the transcript goes to stdout or `-o` once it is done.

`--translate` has Whisper write English instead of the spoken language; to keep both texts, use `--translate-to`. `--word-timestamps` emits word-level timestamps in addition to segments; it is slower and only visible in `-f json`. `--prompt` is a short text that biases the decoder toward specific words, such as proper nouns and jargon. `--diarize` identifies speakers and tags each segment, which is slower and loads a second model; `--speakers` hints how many there are, and without it the diarizer detects them. `--summarise` generates a summary and chapter markers with the on-device language model, on macOS 26 and later. For a video link, `--prefer-existing-subs` downloads the existing captions instead of running Whisper. `--save <path>` also saves a `.parola` bundle (audio, transcript and manifest) to that path, `--library` names the library folder to check for duplicates and to save into (the app's library by default), and `--verbose` (`-v`) turns on verbose logging.

While a file is transcribed, stderr shows how far it has got when the file's length is known: a bar in a terminal, and a line at every 10 % when stderr is a log or a pipe. Under `--mcp` the `transcribing` events carry a `fraction` from 0 to 1.

`--save-to-library` adds the run to Parola's library as an entry with a copy of the audio, and prints the entry's id on stderr. `--folder` files it in a library folder that already exists, given as a path such as `Clients/Acme`. A file the library already holds gets a second entry unless `--skip-duplicates` skips it. To keep every run without the flag, turn on Keep transcripts in the Library in Settings ▸ MCP & Automation; a file the library already holds isn't saved again then, and `--no-save-to-library` leaves one run out.

## Drive the running app

`parola app` drives the running app over its automation bridge, which Settings ▸ MCP & Automation turns on. `parola app <command> [json]` sends one command and prints the reply, and `parola app transcribe` queues files in the app and, with `--wait`, follows them until each is done:

```sh
parola app transcribe week1.m4a week2.m4a -l en -f srt --output-dir ~/Transcripts --wait
```

[test-bridge.md](test-bridge.md#from-a-shell) has the details.

## The library

The library can be read from the terminal with the app open or closed. `search` prints each entry's id, day and title with the lines that match and their times (`--json` for scripts), and takes the words, quoted phrases and tokens [the search field takes](mcp.md#parola_search_library). `show` prints a transcript, `export` writes it in any export format to stdout or `-o`, and `ask` answers a question with Apple Intelligence on this Mac and lists its sources:

```sh
parola library search launch person:Anna after:30d
parola library show <id>
parola library export <id> --format srt -o talk.srt
parola ask "What did we decide about the launch?" --folder Clients/Acme
```

To read a transcript's chapters and flags, give its library id or a `.parola` bundle:

```sh
parola library marks <id> --json
```

## Words and snippets

`parola words` and `parola snippets` list the Words list and the dictation snippets. `add` and `remove` go through the running app, which holds both lists, so its automation bridge has to be on; with Parola closed they change nothing and say so:

```sh
parola words add "post gress" Postgres
parola words remove "post gress"
parola snippets add "my address" "12 Main Street"
```

## Record

`parola record` records from the microphone or from system audio, then transcribes. `--source` (`-s`) is `mic` or `system`, `mic` by default, and `--seconds` (`-d`) is how long to record; without it the recording runs until Ctrl-C. It also takes `--model`, `--language`, `--translate`, `--format`, `--output`, `--prompt`, `--verbose` and `--stream`; `--stream` writes partial transcription to stderr as audio comes in.

## Burn subtitles

`parola burn <video> --output <path>` burns subtitles into a video. `--srt` is the SRT file to burn in and `--parola` is a `.parola` bundle whose transcript is rendered to SRT on the fly; give one of them, not both. `--font` sets the subtitle font (Helvetica-Bold by default) and `--font-size` its size in pixels on a 1080p frame, which other frame sizes scale (28 by default).

## Models and benchmarks

`parola bench` benchmarks the installed models on a corpus and prints a markdown table. `--corpus` is a directory of `.wav` files and without it a short clip is synthesised, `--models` is a comma-separated list of model variants (every installed catalog entry by default), `--language` is a language hint, and `--snapshot` is where to write a JSON snapshot, by default in `~/Library/Application Support/Parola/benchmarks`.

`parola models list` groups the models by category, and `--flat` lists them ungrouped. `parola models rm <name>` deletes a downloaded model or moves an added one to the Trash; with `--leftovers` it deletes only the unused copies of that model and keeps the one in use. The `parola library` commands and `parola ask` use the app's library unless `--library` names another folder.

## When something goes wrong

If something goes wrong, `parola diagnostics` collects what this Mac runs and what Parola logged when it failed. It writes `Parola-Diagnostics-<date>.txt` in the current directory and prints the path. The report holds no transcript text, file names, or paths, so you can read it before you attach it to a bug report. Pass `--stdout` to print it instead of writing a file, and `--clear` to delete the recorded diagnostics once the report is out (a file a live process is still writing is spared).
