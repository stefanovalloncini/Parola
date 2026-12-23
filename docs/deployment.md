# Managed deployment

Parola reads deployment policy from the standard managed-app configuration
dictionary: the `com.apple.configuration.managed` key in the app's defaults
domain (`app.parola.ParolaApp`). Push it with MDM, or write it directly on a
Mac without MDM:

```sh
defaults write app.parola.ParolaApp com.apple.configuration.managed \
  '{ enabledFeatures = (dictation, ai); }'
```

Configuration is read at launch; relaunch the app to apply changes. The
`parola` CLI and the `parola-mcp` server read the same domain, so one dict
governs every frontend.

## Keys

| Key | Type | Effect |
|---|---|---|
| `enabledFeatures` | array of strings | Allowlist of feature units. Absent: everything on. Present: exactly the listed units run — their UI disappears, their subsystems never start, and the CLI, App Intents, URL scheme, and MCP bridge refuse them. Unknown names are ignored. Empty array: all ten units off; file transcription, library, export, search, and settings still work. |
| `defaultModel` | string | Model id selected at first launch. |
| `allowedEngines` | array of strings | Restricts transcription engines and the model catalog. |
| `disableDictation` | bool | Legacy switch for the `dictation` unit. |
| `disableDictationHistory` | bool | Keeps no dictation history: nothing is recorded, what exists is deleted at launch, and the History page, menu and settings go away. |
| `disableYouTubeIngestion` | bool | Legacy switch for the `youtube` unit. |
| `disableDestinations` | bool | Switch for the `destinations` unit (Send To). |
| `disableCloudLLM` | bool | Blocks cloud LLM providers; on-device AI keeps working. |
| `disableModelDownloads` | bool | Blocks new model and voice downloads. Installed models and voices keep working. |
| `requireEnglishOnly` | bool | Forces English transcription. |
| `aiServices` | array of dicts | AI services set up for everyone, listed first in Settings → AI → AI Services. See below. |
| `disableCloudTranscription` | bool | Keeps every file's audio on the Mac: no online service is offered for transcription, and one picked before falls back to the on-device model with a line saying why. `disableCloudLLM`, or an `allowedEngines` list without `cloud`, does the same. |
| `hidePersonalData` | bool | Hides every kind of personal data Parola finds in exports, copies, shares, prints and Send To, whatever the person's own switch says. Names, addresses and numbers can be missed. Audio, videos, `.parola` files, the `parola` CLI and the MCP server are not covered. |
| `hidePersonalDataFromOnlineAI` | bool | Does the same in the text sent to online AI services; the answer gets the words back on the Mac. A file transcribed online still goes out with every voice, without the custom vocabulary. |

Legacy booleans intersect with `enabledFeatures`; the most restrictive
combination wins.

## AI services

Each dict in `aiServices` is one service:

| Key | Value |
|---|---|
| `kind` | `openAI`, `anthropic`, `groq`, `cerebras`, `ollama` or `custom` (any OpenAI-compatible server). |
| `name` | What the pickers call it. Defaults to the kind's name. |
| `model` | The model it answers with. Needed for `ollama` and `custom`; the others default to their usual model. |
| `endpoint` | The server's address. Needed for `custom`; `ollama` defaults to `http://127.0.0.1:11434`. |
| `transcriptionModel` | For `custom`: the model the server's `/audio/transcriptions` takes. With it, people can pick the service for files; without it, the service only answers AI tasks. |
| `largestUploadMB` | For `custom` with a `transcriptionModel`: the largest part of a file sent at once, in whole megabytes from 0 to 1000000, as a number or as text. `0` is no limit. Defaults to 25; any other value is ignored. |

```sh
defaults write app.parola.ParolaApp com.apple.configuration.managed \
  '{ aiServices = ( { kind = ollama; name = "Team Ollama"; endpoint = "http://ollama.example.internal:11434"; model = "llama3.2:3b"; } ); }'
```

People can't edit or remove these services, but they pick which tasks use
them, and they can add services of their own. The configuration never holds
an API key: each person types theirs in the service's editor, and it is kept
in their keychain. An entry with an unknown kind, or without what its kind
needs, is skipped. A service that sends transcripts off the Mac still asks
each person once before it does, and `disableCloudLLM` hides it.

An OpenAI or Groq service, preset or not, can also transcribe files, and so
can a custom service with a transcription model, set by `transcriptionModel`
or in the editor of one a person adds. A person picks one under Online
services in the model picker, and the audio of each file they open or drop,
or link they paste, is then sent to it. A watched folder can be set to one in its options, and Transcribe
Again offers them for the transcript of a file or a link. A custom service on
this Mac or on a private address follows the same rules as a hosted one.
`disableCloudTranscription` keeps every file's audio on the Mac without
hiding the service from AI tasks.

## Feature units

`dictation`, `meetings`, `micRecording`, `liveCaptions`, `youtube`, `batch`,
`ai`, `automation`, `watchedFolders`, `destinations`.

Read Aloud is not a unit. It always works with the voices built into macOS and with voices already installed; `disableModelDownloads` stops new voice downloads.

A dictation-only deployment:

```sh
defaults write app.parola.ParolaApp com.apple.configuration.managed \
  '{ enabledFeatures = (dictation); }'
```

Remove the policy:

```sh
defaults delete app.parola.ParolaApp com.apple.configuration.managed
```

When any managed key is set, the About window shows a note that features are
managed by the deployment. Without MDM the dict is plain defaults, so a user
with terminal access can undo it; the lock is against the UI, not a
determined administrator.
