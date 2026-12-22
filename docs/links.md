# parola:// links

Parola answers `parola://` links, so a script, a launcher, a notes app or an MCP client can open a part of the app or start a take. A link never deletes, sends or changes a transcript. Parameters it doesn't know are ignored, and a value must be percent-encoded (`%20` for a space).

The Parola Dev build uses `parola-dev://` in place of `parola://`.

| Link | What it does |
|---|---|
| `parola://search?q=<text>` | Shows the Library with the search field filled in and focused. Without `q`, it shows the Library with the field focused. |
| `parola://settings` | Opens Settings. |
| `parola://settings?pane=<name>` | Opens Settings at a pane. An unknown name opens General. |
| `parola://record` | Starts a microphone take, or shows the one that is running. |
| `parola://record?title=<text>` | The same, with the take titled. A calendar title does not replace it. |
| `parola://meeting` | Starts a meeting take (Mac audio and the microphone), as Record Meeting does, or shows the one that is running. |
| `parola://meeting?title=<text>` | The same, with the take titled. |
| `parola://open?entry=<id>` | Opens a transcript. An id the library doesn't hold does nothing and writes one line to the log. |
| `parola://open?entry=<id>&tab=<tab>` | Opens it on `transcript`, `summary`, `chat` or `notes`. A tab that is off or unknown leaves the transcript. |
| `parola://open?entry=<id>&t=<time>` | Opens it and plays from a time in seconds or as `1:23`. `t` wins over `tab`. |
| `parola://transcribe?path=<file>` | Transcribes a file. |
| `parola://dictate`, `parola://stop` | Starts and stops dictation. |

`record` and `meeting` ask for the same permissions and meet the same refusals as the menu items, and they bring up the Stage while a take runs.

Pane names are the ones Settings keeps: `general`, `customization`, `watchedFolders`, `recordMeetings`, `shortcuts`, `microphone`, `liveCaptions`, `dictation`, `snippets`, `words`, `localModels`, `transcriptionDefaults`, `translation`, `readAloud`, `people`, `ignoredSegments`, `exportFormats`, `batchExport`, `autoExport`, `sendTo`, `integrations`, `aiServices`, `prompts`, `automation`, `updates` and `advanced`.

```sh
open "parola://search?q=budget%20review"
open "parola://settings?pane=dictation"
open "parola://meeting?title=Weekly%20sync"
open "parola://open?entry=2026-07-04-1201-a1b2&tab=summary"
```
