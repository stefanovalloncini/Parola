# Changelog

## 1.1.0 — 2026-12-25

The changes you are most likely to notice:

- Ask Library answers questions across your recordings and shows the lines each answer comes from. Catch Me Up, in the live transcript panel, sums up a meeting still being recorded.
- Edit by voice: select text in any app and say what to change. You can also ask a question aloud, or speak and have the text go in translated.
- During a recording you can write notes that keep their time, and mute or change the microphone.
- A transcription opens at once on the page its text ends on. With Whisper the first lines come within seconds.
- Cohere Transcribe 2.0 Nano made the fewest mistakes in our tests on Italian and on voices far from the microphone, and Parakeet TDT Ultra is the fastest model. Apple Speech transcripts get word timings and speakers.
- Trim Audio… cuts parts out of a recording, and Compare with Previous shows what a new transcription changed.
- The Library can list your next meetings from the calendar, and Join & Record opens the call and records it.
- Qwen3.5 4B, a language model you can download, writes summaries and answers on your Mac. Hide personal data puts placeholders in what you export, copy or send.

### Dictation
- Edit by voice: select text, hold Shift with the dictation shortcut and say what to change ("shorter", "in English"). The result replaces the selection, and History keeps the original. With nothing selected, what you ask for is written at the cursor.
- Ask by voice: record a shortcut in Settings ▸ Shortcuts and ask about the selected text or your library. Nothing is typed unless you press Insert.
- Dictate and translate, another shortcut there, writes what you say in the language you picked.
- Dictation reads the text around the cursor, to continue your sentence and spell its names. Settings ▸ Dictation turns this off. Password fields are never read, and an online service gets the text only if you allow it there.
- Corrections and Find & Replace are one list now, in Settings ▸ Words and Snippets ▸ Words. Each entry applies to dictation, transcripts or both. Your entries move over on their own.
- When you fix a misheard word right after dictating it, Parola adds the pair to Words and offers Undo. Learn from my fixes turns this off.
- In terminal apps, line breaks become spaces, so a long dictation doesn't run as several commands.
- Parola can press Return after the text goes in, always or when you end with "send". Off by default, and each app can differ.
- A mouse button can start dictation, and a key other than Escape can cancel it.
- Spoken punctuation works in Spanish, French and German too.
- Snippets can have several lines and fill in the date, the clipboard or your name. The cleanup no longer rewrites them.
- Fits the app, a new cleanup style, is casual in chat apps, formal in email and leaves your words as spoken elsewhere.
- Apply Prompt to Selection, in the dictation menu, runs a saved prompt on selected text in any app.
- A dictation cut short by a quit or a crash comes back in History, ready to transcribe or delete.
- Transcribe With, in a dictation's menu in History, runs its audio again on another model.
- When the cleanup changes a number, a date or a name you said, Parola asks again, then puts your words in as spoken.
- Parola says when the microphone hears nothing at the start of a dictation, and offers other models when yours doesn't speak your language.
- A cleanup model on this Mac gets ready while you speak, so the text arrives sooner.

### AI
- Ask Library (⌘⇧A) searches the whole library, a folder, a person, recent days or the recordings you pick. A click on a source opens it at that line. Apple Intelligence answers on this Mac, also for Catch Me Up, unless you pick another service for Library questions in Settings ▸ AI ▸ AI Services.
- Qwen3.5 4B can be downloaded in Settings ▸ AI ▸ AI Services (2.7 GB, on Macs with 8 GB of memory or more) and picked for any AI task. Nothing leaves the Mac.
- Summaries have a Meeting style: what was decided, what is still open, and who does what by when. Automatic uses it for recorded meetings with two or more speakers; Standard stays the default.
- Follow-up email, a new prompt, writes a short email from a meeting, and Open in Mail starts a message with it.
- Add to Reminders… puts the action items you choose in a list in Apple Reminders.
- When people in a transcript say their name or are called by it, Parola offers it for the unnamed speaker. Nobody is named until you choose Use. Settings ▸ People turns this off.
- Answers and summaries show headings, lists and tables instead of Markdown marks.
- When a model refuses a part of a long transcript, the summary covers the rest and says which minutes are missing. It used to fail as a whole.

### iPhone and iPad
This is the first version made for the App Store. If you built the app from source before, this is new:

- Summaries, notes with their times, labels and the Words list, as on the Mac.
- You can name one turn, merge two speakers, and delete a recording's audio but keep its transcript.
- A red microphone in the library records with one tap, and the Lock Screen shows the last line heard.
- Live Captions work with Parakeet and Apple Speech too, and go on after a call.
- Without Apple Intelligence, as on an iPhone 12, summaries, prompts and chat aren't shown, and Settings says why. A summary or chat that came with a transcript can still be read.
- Only models your iPhone has the memory for are offered. With 6 GB, Whisper Small is the recommended one. A first start chooses it on every phone, no longer Whisper Tiny.
- For an hour of sound or more, an iPhone 12 or 13 says about how long the transcription takes.
- Settings, menus and lists are in a clearer order, with your own ignored phrases before the suggested ones.
- After a call, a recording tries for longer to go on, and a notification says so when it is still paused.
- "Not Now" to a model download records on without words, to transcribe later. It used to record nothing.
- The screen stays on during Live Captions, and what was said before a lock stays on the page.
- A recording started from Control Center says why it can't run while Live Activities are off.
- Long recordings use less battery and storage.
- Labels, speakers, captions and other small pages are easier to read, and so are buttons in the dark.
- Holding a line of a transcript no longer cuts its first letters.
- The app is in Spanish, French and German too.
- Siri and Shortcuts ask for the unlock before they read or change transcripts. Actions that couldn't run there are gone, and the dictation keyboard is left out for now.
- A recording stops and says why when the iPhone is full, and waits when the microphone goes away. One with words missing is transcribed again from its audio.
- A recording is kept when you lock the phone right after Stop, and a file when its transcription fails.
- Sharing or importing a very large video could make Parola crash at every start. It no longer does.
- A tapped notification opens its transcript, and a file received by AirDrop no longer stays behind in Files.
- On iPad, Delete Audio could erase the audio of another recording, and emptying Recently Deleted could take a transcript you had just recovered. Neither happens now.
- When the date jumps ahead, Recently Deleted keeps everything for three more days.

### Recording and meetings
- Notes, on the Stage and in the Recording menu, opens a notepad beside the live text. Afterwards they are in a Notes tab, where a click on a time plays it. Automatic exports leave them out, and so does Send To unless you turn on Notes for a destination.
- Mute your microphone from the pill, the Stage, the menu bar item or the Recording menu. The recording goes on, with silence where you were muted.
- Change the microphone during a recording from the Stage or the menu bar item. The recording stays in one file and in time.
- Show upcoming meetings from Calendar, in Settings ▸ Meetings, lists them in the Library, and Parola asks to record each when it starts. Join & Record is there when the event has a call link. Off by default.
- Suggest speaker names from the calendar, also there and off by default, offers the names of the people invited. Link to Calendar Event… gives an older recording an event's title and guests.
- FaceTime calls count as meetings, so Parola offers to record them, or does so with Record without asking on.
- Settings ▸ Shortcuts has shortcuts to pause, mark and mute a recording from any app.
- A marker can have a label, such as Decision or Question: hold the marker button, now on the recording pill too.
- Parakeet too shows the words of a microphone recording as you speak. Show the words while you record, in Settings ▸ General, turns this off.
- Parola says when the microphone, the call or the recorded app sends no sound, and when a recording has been paused for five minutes.
- Copy Notice for Participants, in the Recording menu, copies a line for the call's chat that says you are recording.
- A recording left waiting because you started another is transcribed once that is over.

### Transcription
- You can go to the Library while a file is transcribed. A row at the top of the sidebar leads back.
- Cohere Transcribe 2.0 Nano works in 14 languages, on files and finished recordings, not on live text or dictation.
- Parakeet TDT Ultra is faster and more accurate than Parakeet v3, which stays for anyone who has it.
- Apple Speech transcripts have word timings when Word timestamps is on, and Detect speakers works on them.
- Transcribe Link takes several links at once, and a YouTube playlist offers all its videos or only the first.
- With an online service picked for files, several files added at once now go there too, and each row in the Queue names it.
- Transcribe Again and a watched folder can use an online service too, and so can a custom AI service once its transcription model is named.
- A watched folder has its own choice of exporting the recording and the AI summary.
- Add Model…, in Settings ▸ Local Models, adds a WhisperKit model folder of your own.
- Downloads of models and voices go on from where they stopped, beside other work, and wait for Wi-Fi on a limited connection unless you press Download Anyway.
- Settings ▸ Local Models recommends a model, repairs a damaged one and offers unused ones for deletion.

### Working with transcripts
- Trim Audio… cuts the silence at both ends or any stretch in the middle, and plays the result first. Lines, flags and chapters move with the audio. The original stays in Recently Deleted for 30 days; Restore Original brings it back.
- Transcribe Again keeps the transcript it replaces. Compare with Previous shows the changes word by word, a click plays them, and Keep This One keeps either transcript.
- Hide personal data puts placeholders for names, phone numbers, addresses and words of your own in what you export, copy, share or send. A second switch, in Settings ▸ AI ▸ AI Services, does it for online services and puts the real words back in the answer. Both are off by default. Some can be missed, so look it over. Audio transcribed online, programs connected through MCP and the `parola` command still get every word.
- A thin band under the player shows who speaks when.
- A click on a speaker's name renames all turns or only that one. The Speakers sheet shows how long each person spoke, plays their voice and merges two into one.
- Send To can create a note in Bear or Apple Notes.
- Copy Time (⌃⌘C) copies the player's time, Copy Timestamp a line's, and Copy Flags as Timestamps a list of your flags.

### Library
- View ▸ as Grid shows the library as cards.
- Labels have colors and a section in the sidebar, where you can rename, merge and delete them.
- Keep only the transcript, in Settings ▸ General, deletes the audio of each new recording or file a day after it's transcribed. Delete audio after does so after 30, 90 or 365 days. Both are off by default, and Keep Audio spares a recording.
- Delete Audio… works on several rows at once.
- File ▸ Export Library as CSV… writes your transcripts to one file, and Import Meetings from CSV… reads such a file or another app's.
- Statistics has one choice of week, month, year or all for the whole page.

### General
- Three desktop widgets: Last Transcript, Record and Today. Settings ▸ General can keep titles out of them.
- Install updates automatically, in Settings ▸ General ▸ Updates, installs them when you quit Parola. Off by default.
- After an update, Parola shows once what is new. Help ▸ What's New in Parola brings it back.
- Short tips, one a day at most, point out recent features. Settings ▸ General turns them off.
- The Supertonic voices for Read Aloud need one new download (about 172 MB) after this update.
- The introduction is one page. Parola works with Apple Speech at once, and the Library offers a more accurate model to download.

### Command line
- Settings ▸ MCP & Automation installs a `parola` command that updates with the app. `--version` shows its build.
- `parola library search`, `show` and `export` read your library, and `parola ask` answers a question across it with Apple Intelligence.
- `parola words` and `parola snippets` list, add and remove entries. All but listing needs the automation bridge.
- `parola transcribe` shows its progress, and `--save-to-library` keeps the transcript and its audio in the library.
- `parola app` sends commands to the running Parola. `parola app transcribe --wait` queues files there and follows them.
- On a managed Mac, an environment variable can no longer replace the configuration for `parola` and `parola-mcp`.

### Automation
- Settings ▸ MCP & Automation connects Claude Code, Cursor and Codex with one button. The settings block shown before didn't work in Codex.
- Keep transcripts in the Library, also there, saves what a connected program or the `parola` command transcribes.
- New MCP tools read a whole transcript, ask the library, rename, label and move an entry, add a note, and change Words.
- `parola mcp --allow <folder>` keeps the MCP tools' files inside the folders you name and turns off deleting and changing settings. Edits need `--allow-edits`: [docs/mcp.md](docs/mcp.md).
- The first `parola://` link that would start a recording, a meeting or dictation now asks you, and the answer holds until you quit Parola.
- New links search, open a Settings page or a tab, start a meeting and title a recording: [docs/links.md](docs/links.md).
- `parola_transcribe` no longer replaces a file at `output_path` unless you pass `overwrite: true`.
- Parola asks before a program on the automation bridge adds an online AI service or changes its address.
- Parola also asks before such a program deletes a recording, its audio or your dictations for good.
- Add to Note, an action in Shortcuts, adds text to the note on a transcript line.
- On the bridge, `startBatch` and `addBatchFiles` take a language, a model and export choices, and `waitForAutomationConsent` waits for your answer.

### Improved
- The Settings list has 18 rows instead of 27. Customization is now Appearance, Record Meetings is Meetings, and Ignored Segments is Ignored Phrases. The search still finds the old names.
- When something fails, the message says what happened and what you can do, in your language.
- File transcription runs in a separate process. If it crashes, only its own jobs fail, and its memory goes back to the Mac when the model unloads.
- VoiceOver opens a transcript with one press, flips the switches in Settings, finds each side of a meeting and says when a transcription, a summary or an answer is done.
- You can leave Transcribe Again while it runs. A notification tells you when a transcription fails or the Queue stops, and Send To and exports say when they are done.
- Sheets, the Queue and the library's pages have a clearer order. The Library shows one row of folders, and Show All brings the rest.
- Controls light up under the pointer, speaker colors are easier to tell apart, and scrolling a transcript is smoother.
- A file you gave a name keeps it as its title. The AI title is for recordings and for names like REC_0001, with the file's name beside it, and Settings ▸ General shows it always or never. Transcripts you already have stay as they are.
- Detect Speakers… finds out who is talking in a transcript without speakers. It is in the Transcript menu and, under People, in the column beside the text.
- At the usual window size a transcript's Share button is in the toolbar. Format and Ask AI are under … beside it.
- Right-click a wrong word and choose Edit Segment to correct its line.
- The empty Library says what Microphone and System Audio are for, and Dictations names the key to hold.
- Dictation waits while macOS asks about the microphone, and says when it may not use it. It used to say that the microphone didn't respond or that no sound came in.
- A download that gets no answer says that it is waiting for the connection.

### Fixed

Recordings:

- In a recording of one app, what it played after a silence came too early, on top of your own words, and lines could go missing from the transcript. The end of your side could be cut off. Recordings you already have stay as they are.
- In a meeting, your microphone stays in step with the other side: in long meetings, after a pause, and when it drops out for a while.
- When a microphone drops out for a second and carries on, what you say next keeps its place in the recording. It used to move forward by the time that was missing.
- What is said during a pause stays out of the recording. A moment of it could get in, and on a busy Mac several seconds.
- A recording stops before the disk is full and says why, and Parola no longer says a recording was saved when it wasn't. It also records when the library is on another disk.
- One failed step of the speech model no longer ends a recording or a meeting's live text.
- A quit right after a meeting's Stop left its rough live text for good. Parola now finishes the full transcription at the next launch, or marks the text as live.
- When a meeting's full transcription replaced the live text, the chat, summary, chapters and action items you had made were deleted. They stay now, and the Auto-Export files are written.
- Pressing Cancel while a recording finishes no longer saves a transcript with parts missing.
- Sound only in the right channel came out as silence in a recording of the Mac or an app. The online services, and Parakeet in the `parola` command and the MCP server, heard only the left channel of a stereo file.
- Recording an app picks up again when its sound stalls, and no longer hangs or plays at the wrong speed when the output device changes.
- The recording shortcut works while the last recording is still being saved.
- A recording no longer gets the title of a colleague's meeting on a shared calendar.
- When nothing has been heard for 30 minutes, a silent notification says that Parola is still recording, with a button to finish. It never stops by itself.
- A recording that runs past midnight is listed under the day it began. Recordings you already have stay where they are.
- When the Mac's clock is set during a recording, by you or by the network, its time, markers and notes stay right.
- When a screen is unplugged or a lid closed in a meeting, Parola tries for ten seconds to get the Mac's sound back. It used to give up at once.
- A recording of more than 18 hours opens again after a crash.

Transcripts and lists:

- A file deleted, or on a disk pulled out, while it is transcribed leaves its transcript in the library, without the audio. It was lost.
- MP3 files joined into one were transcribed only as far as the first. Parola reads them all, and plays them all.
- Apple Speech heard only the first channel of a file, so an interview with a microphone on each side came out with one of the two people. Transcribe such a file again to get both.
- A file that is cut short or damaged says how much of its sound is missing, and the lines after the damage keep their time.
- A stereo file whose two sides cancel each other out, or a 32-bit recording that is far too loud, no longer gives an empty transcript.
- Parola reads a recording whose recorder switched off before it was finished, and TV recordings (.ts). With ffmpeg it also reads old .avi files and half a download. A file it can't read says why.
- When a video's sound starts late, its lines and subtitles are in time with the picture.
- Parola asks before a quit that would end a transcription, a translation, an export or the burning of subtitles. Files and links that waited are there again at the next launch, and a transcript finished just before the quit is no longer lost.
- An edit, a summary or a chat that couldn't be saved looked saved. Parola now says so.
- The 30-day clean-up of Recently Deleted no longer takes a transcript you have just recovered, and Delete no longer takes rows hidden by a search.
- A library folder that is a link to another disk no longer looks empty.
- When the date jumps ahead, Parola waits three days before it deletes anything by age. A wrong clock could empty Recently Deleted and the dictation history at the next launch.
- Sheets, new names and unfinished edits stay with their own transcript when you open another one.
- Transcribe Again waits for a running file instead of stopping it, runs again when a recording interrupts it, and leaves the earlier transcript open when it fails. Notes written meanwhile no longer end up on another line.
- A list Parola can't read, such as Words after going back to an older version, is no longer replaced by an empty one.
- Going back to an older version no longer deletes the audio of dictations that version can't read.
- A snippet file imported again no longer makes pairs that are deleted together.
- Burning subtitles replaces an existing video only when the new one is whole.
- When part of the audio couldn't be read or transcribed, the transcript says so.
- With words in Custom vocabulary, Whisper got the time of every word wrong and could lose lines.
- Editing a line keeps the timings of the words you didn't change, and a line edited during a translation no longer gets the translation of its old text.
- Two speakers joined under one name keep the person of the one that stays.
- Chinese and Japanese text no longer gets spaces that don't belong there.

Privacy:

- With Include clipboard on, a password copied from a password manager no longer goes to the cleanup model.
- Audio and transcripts no longer follow an online service's redirect to another host.
- Retry on a watched folder's file no longer sends it to the online service picked for files you open.
- Ollama models that run online count as an online service, so Parola asks before it sends them text.
- A watched folder's exports no longer carry the audio file's full path, which sync could take to iCloud. A file exported before gets one numbered copy the next time.
- Through MCP or the automation bridge, a program could read, change or delete a `.parola` document outside the library, permanently delete a transcript still in it, and open any app. None of this is possible now.
- Parola asks before a settings file or a connected program adds a new place your transcripts go to, and before a connected program opens an unfamiliar link.
- Documents from other people are checked more carefully when you open them.
- Only Parola's own actions, shortcuts and links can start dictation.
- A custom AI service gets only the key you saved for its server.
- Parola accepts updates only from a feed signed by its developer.

AI:

- Apple Intelligence often summed up Italian, Spanish, French and German recordings in English, or took minutes. Summaries and titles come in the recording's language now, and a greeting in another language doesn't change it.
- Chapters start at the right line, and a local model no longer loses them when it writes in another language than English.
- When Apple Intelligence gives a chapter the wrong time, Parola moves it to the line its title speaks of, and a long recording no longer lists the same action item again and again.
- A reply that a model cuts off for length is no longer used as if it were whole.
- Long summaries on a slow model no longer fail while it is still working.
- Audio is no longer sent a second time to a slow online service, which could charge twice.
- Chat keeps your question and its reply when you leave the page, and a prompt keeps its answer. Chat also finds the right lines in long transcripts.
- Action items follow a renamed speaker, and summaries sent to Notion and Obsidian keep their headings and lists.
- Professional tone keeps your numbers and names, and the Email cleanup style adds no subject line or greeting.

Everything else:

- On a busy Mac a dictation could type its words twice.
- Two dictations that end at almost the same moment both reach the app. The second could be pasted twice in place of the first.
- A silent dictation, or a pause at the end of one, no longer types [BLANK_AUDIO], [Silence] or an invented sentence into your text.
- Parola no longer crashes in small windows on macOS 27.0.
- The default model stays when the disk with your models isn't connected, and canceling a transcription no longer stops a model download.
- A Whisper model works offline from its first transcription.
- When the speech model crashes during a file, as it can in one of many hours, Parola runs the file once more by itself.
- A file that is still only in iCloud says so when Parola can't read it in time.
- When a hotel's login page or a proxy stops a download, Parola says so.
- Watched folders take files dated in the future, as a recorder with a wrong clock writes them.
- With Fn alone as the dictation key, Fn and a media key no longer start a dictation.
- A transcription no longer slows down for a call when there is none.
- Texts that stayed in English, also in Shortcuts, follow the interface language, and many translations are corrected.
- Speakers are numbered as they first speak. A transcript could start with Speaker 2.
- Lines two people share are split where the voice changes, also between you and the call and in Detect Speakers Again. Many were under the wrong name, or none.

## 1.0.0 — 2026-12-05

The first release. Parola runs speech-to-text on your Mac: files, recordings, meetings and dictation.

### Transcription
- Transcribe audio and video files, links to a page or a media file, or a batch queue.
- Three engines: WhisperKit (Whisper `tiny` to `large-v3_turbo`), Parakeet TDT 0.6B v3 for 25 European languages, and Apple Speech.
- Word-level timestamps, speaker detection and naming, translation, and search across the library.
- One file per speaker (a podcast, an interview) comes out as one transcript with every line under its speaker.

### Recording and meetings
- Record the microphone or system audio, with a prompt when a call starts in a meeting app or a browser.
- Live transcription with speaker labels, and on-screen live captions.
- Flags and chapters while you listen: press M to flag a moment, start a chapter from any line.

### Dictation
- System-wide dictation with per-app rules, snippets, corrections and voice commands.

### Working with transcripts
- Export to SRT, VTT, TXT, DOCX, PDF, FCPXML, LRC and more; burn subtitles into video.
- Full-screen video with the transcript as captions.
- Summaries, chapters and chat through Apple Intelligence, Ollama, or a cloud provider with your own key.
- Read a transcript or a summary aloud with the voices built into macOS or downloaded on-device voices.
- Send finished transcripts to a webhook, an Obsidian vault or Notion.

### Automation
- Watched folders, App Intents and Shortcuts actions.
- The `parola` command-line tool and an MCP server.
- An MDM profile can switch whole features off.

The interface is in English and Italian. Requires macOS 26 on Apple Silicon.
