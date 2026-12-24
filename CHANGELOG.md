# Changelog

## Unreleased

The changes you are most likely to notice:

- Ask Library answers questions across your recordings, and Catch Me Up sums up a meeting while it is still being recorded.
- Edit by voice: select text in any app and say what to change.
- During a recording you can take notes that keep their time, and mute or change the microphone.
- A transcription opens at once on the page its text ends on, and with Whisper the first lines come within seconds.
- Cohere Transcribe 2.0 Nano and Parakeet TDT Ultra are new models. Apple Speech transcripts get word timings and speakers.
- Trim Audio… cuts parts out of a recording, and Compare with Previous shows what a new transcription changed.
- The iPhone and iPad app comes in the Mac's five languages, with labels, notes and the Words list.

### Dictation
- Dictation types into terminal apps instead of pasting, and line breaks become spaces so a long dictation doesn't run as several commands.
- A mouse button other than left and right can start dictation, as push-to-talk or toggle.
- The key that cancels a dictation can be changed in Settings ▸ Shortcuts. Escape stays the default.
- Return can be pressed after the text goes in, always or when a take ends with a send word ("send", "invia", "enviar", "envoyer", "senden"). Off by default.
- Each app in Settings ▸ Dictation can follow that choice, never send, or always send. With Never, a send word stays in the text.
- Spoken punctuation ("comma", "new line", "question mark" and the rest) works in Spanish, French and German too.
- The dictation overlay says when the microphone hears nothing in the first moments of a take, and names the microphone.
- A dictation cut short by a quit or a crash comes back in History at the next launch, ready to transcribe or delete.
- Dictation reads the text around the cursor, so the cleanup continues your sentence and the speech model spells the names already in the field. Password fields are never read, and online cleanup services get the text only if you allow it in Settings ▸ Dictation.
- Edit by voice: select text, hold Shift with the dictation shortcut and say what to change ("shorter", "in English"). The result replaces the selection, and History keeps the original. With nothing selected, what you ask for is written at the cursor. A separate shortcut can be set in Settings ▸ Shortcuts.
- Apply Prompt to Selection, in the dictation menu, runs a saved prompt on the selected text in any app.
- Snippets go in exactly as you wrote them, also when a clean-up style is on. The clean-up could rewrite a signature or an address before. A snippet's text no longer sets off another snippet.
- A snippet can have several lines, and an Insert menu adds what is filled in as you dictate: the date, the clipboard, your name and more.
- Transcribe With, in a dictation's menu in History, runs its audio again on another installed model that speaks its language.
- A clean-up that runs on this Mac, with Apple Intelligence, Qwen3.5 4B or Ollama, gets its model ready while you speak, so the text arrives sooner. A model that doesn't fit in memory beside the speech model waits until you stop.
- The dictation overlay, the notch pill and the dot follow the window you work in to another display. A place you dragged one to is kept on each display.
- When the dictation model doesn't speak your language, Settings ▸ Dictation offers up to two that do, installed ones first.
- The minimal dictation dot says “Nothing heard” in words instead of an empty circle, and the overlay no longer dims the first line you say.
- Ask by voice: record a shortcut in Settings ▸ Shortcuts and ask aloud. The answer shows in the dictation pill, from your library or about the text you selected, and Insert, Copy and Ask More are under it. Nothing is typed unless you press Insert.
- Dictate and translate: record a shortcut in Settings ▸ Shortcuts, speak, and the text goes in in the language you picked. Names in your Words list stay as they are.
- A new cleanup style, Fits the app: casual in chat apps, formal in email, as spoken everywhere else.
- The cleanup styles keep the numbers, times, dates and names you say. If a reply changes one, Parola asks again, then puts your words in as spoken. Dictate and translate and Edit by voice check their numbers too.

### Transcripts and dictation
- Corrections and Find & Replace are one list now, in Settings ▸ Words and Snippets ▸ Words. Each entry applies to dictation, to transcripts or to both, shows how many times it changed text, and can be starred so the speech model hears it first. Existing corrections and rules move over on their own.
- When you fix a misheard word right after dictating it, Parola adds the pair to Words as Learned and shows a notice with Undo. Turn it off in Settings ▸ Words and Snippets ▸ Words.

### AI
- Ask Library (⌘⇧A, or the Library toolbar) answers questions across your recordings: the whole library, a folder, a person, recent days, or the rows you pick with Ask About These…. Each answer cites its sources as [1], [2], and a click opens the recording at that line. The plus in the field runs a saved prompt over anything narrower than the whole library. Answers come from Apple Intelligence on this Mac unless you pick another service for Library questions in Settings ▸ AI ▸ AI Services.
- An Ask Library answer appears as it is written and can be stopped partway. Under it are the recordings it cites, once each, and a button to copy it. A line says when it read only parts of them. Changing the recordings to ask about keeps the conversation.
- Before the first question, Ask Library offers three about your last meeting, a person you record often or a folder. Clicking one puts it in the field.
- A question typed in Chat and not sent yet is still there when you come back to that transcript.
- Catch Me Up, a sparkle in the live transcript panel and an item in the Stage's Live transcript menu, sums up a meeting still being recorded in a few bullet points. It answers on the same model as Ask Library.
- Two new MCP tools: `parola_read_entry` reads a whole transcript with its times and speakers, and `parola_ask_library` answers a question across your recordings with the on-device model, citing the recording and moment behind each claim.
- When someone in a transcript says "Hi, I'm Steve", or asks "Maria, what do you think?" and Maria answers, the People list offers that name under the unnamed speaker with the line it came from. Nobody is named until you choose Use. It runs on its own after a transcription while the Summary model stays on this Mac, with Qwen3.5 4B only when something else, such as the automatic summary, has loaded it (Settings ▸ People turns that off), and Suggest Names, in Ask AI and the People menu, runs it on any transcript.
- Qwen3.5 4B, a language model that runs on this Mac, can be downloaded in Settings ▸ AI ▸ AI Services (2.7 GB, on Macs with 8 GB of memory or more) and picked for any AI task; nothing leaves the Mac. It loads when a task needs it and unloads after five idle minutes. On services other than Apple Intelligence, summaries and chapters now come in the language the transcript is written in, unless you pick another.
- When the model refuses a part of a long transcript, or its reply about it is cut off, Parola asks again. If that fails too, it summarizes the rest and says which minutes are missing. One such part used to lose the whole summary.
- Follow-up email, a new prompt, writes a short email from a meeting: what was decided, who does what, what is still open. Open in Mail, on every prompt's result, starts a message with it.
- Summaries have a Meeting style, in the summary's options: what was decided, what is still open, and who does what by when. Automatic uses it for recorded meetings with two or more speakers. Standard stays the default.
- A recording of a few seconds, such as a greeting or a sound check, gets a one-sentence summary without chapters.
- Summaries sent to Notion and Obsidian keep their headings and lists. The exported summary file, the CSV and the Get Summary shortcut include the action items.
- AI answers and summaries show headings, lists, tables and code instead of their Markdown marks.
- An answer in Arabic or Hebrew hangs its lists, quotes and tables from the right.
- A chat reply keeps coming when you leave the page or open another transcript.
- When an AI service refuses its key or can't be reached, the message has a button to AI Settings, and a summary that failed always has one.
- Add to Reminders… under a transcript's action items adds the ones you choose to a list in Apple Reminders, with the day when the text names one. Yours are already checked, and a task added before isn't added twice.
- Professional tone keeps your numbers, times and names, and tells you when it wrote one that isn't in the text.
- Hide personal data from online services, in Settings ▸ AI ▸ AI Services: the service gets placeholders, and the answer has the real words back on your Mac. The audio of a file transcribed online still goes out as it is.
- A summary by Apple Intelligence is written in the recording's language. In Italian, Spanish, French and German it often came out in English.
- A summary by Apple Intelligence no longer hangs for minutes when the answer loses its way, which also kept other apps waiting for it.
- A new title for a short recording stays in the recording's language. In Italian, some came with a line in English.
- A chapter's heading stands above the line it begins with. It could stand one line too early.

### iPhone and iPad
- The iPhone and iPad app is in Spanish, French and German.
- Delete an entry's audio and keep its transcript, from the library or the transcript's menu.
- Ignore This Phrase… on a transcript line adds it to Ignored Phrases, and Ignored Phrases takes a pasted list, one phrase per line.
- Find & Replace becomes Words, as on the Mac: each entry applies to dictation, to transcripts or to both, and starred or used ones go to the speech model when you dictate. Existing rules move over and apply to both.
- The library sorts by length, by when an entry was last opened and by when it was last edited.
- While you record, the Lock Screen and the Dynamic Island show the last line heard and the sound level of the last ten seconds.
- The player draws the recording's loudness as bars, the played part in the accent color, with a mark at each favorite line.
- Add to Note, a Shortcuts action, adds text to the note on a transcript line (on the Mac too), and the iPhone and iPad show line notes under their lines.
- Notes, under the recording controls on iPhone and iPad, opens a notepad in place of the live text. Each line keeps the time you began it, and the notes are saved with the recording however it ends. A transcript with notes shows them beside its text, where a tap on a time plays from there; Add Note, in the transcript's menu, starts them on any transcript.
- A file that fails or stops transcribing during a recording no longer closes the recording's page or shows it as failed, and the page always asks before it discards a recording that is still running. One discarded while it is being saved no longer stays in the library.
- A file opened while another is being transcribed waits its turn instead of replacing it, and one cut off when iOS closes the app is tried again the next time Parola opens.
- While the model downloads during a recording, Stop, Pause and Mark work as soon as the microphone is on. If the download fails, the page says so and the recording goes on.
- A recording started from the Action Button, Control Center or Shortcuts while the last one is being saved starts when that one is done, or says that it couldn't. Stopping one that still waits for the model download question ends it at once.
- Transcribe on a saved recording asks before it downloads a model over a limited connection, and a page opened again while it runs shows the transcript when it is done.
- Exports, Rename and Shortcuts call a recording by the name the library shows instead of its working file's name.
- Labels on iPhone and iPad, with their colors: the library and the transcript show them, Labels… in a transcript's menu ticks, adds and recolors them, and the library's More menu shows one label's transcripts at a time.
- The app has its icon on the Home Screen, the same drawing as on the Mac.
- Opening the app no longer flashes a green screen first: the launch screen is white, or black in Dark Mode, like the page that follows.
- The introduction's pages scroll when larger text makes them taller than the screen, and the main button stays in view.
- The model page's headings and descriptions follow the interface language, and on an iPad the welcome page says iPad instead of iPhone.
- The introduction asks for the language before the model.
- Introduction pages move with Continue, Back and Skip, not by swiping, so the model page's download question and the microphone prompt can't be passed by accident.
- The introduction's green wash shows in Dark Mode too.
- The microphone page has a single Continue, which leads to the system's question. When access is off, the page says where to turn it on and waits for another tap.
- Every introduction page after the first starts its headline at the same height, with the picture below the text. On iPad the pages sit in one centered column with larger type.
- The welcome page shows the app's mark, rising once as the app opens, with the name under it and its three promises as separate lines.
- The model page offers two cards, the quick first pick and the recommended model, each with its download size. More models opens the full list of models that can record.
- The last introduction page says Get Started. Record a first note starts a take, and Record from anywhere shows the Action Button, Control Center and the Lock Screen as chips that each open their steps; iPad shows Control Center only.
- The last introduction page follows the model download started on the model page: its progress, then ready, or what went wrong with Try Again. A model not downloaded yet says it will download at the first recording or file.
- With VoiceOver, each introduction page starts at its headline.
- With Reduce Motion, introduction pages change in place instead of sliding.
- Once you agree to download a model over a limited connection, Parola doesn't ask again until that download ends, so a first recording during the download starts without the question.
- The clean-up that empties Recently Deleted after 30 days no longer takes a transcript you have just recovered, on the Mac too.
- Deleting for good from Recently Deleted takes only transcripts that are on screen and still there, not ones just recovered or hidden by a search, and the question says how many.
- On iPad, a transcript's page acts only on the transcript it shows. A chat answer that came late, or a transcript that couldn't be opened, left one transcript's title over another, and Delete Audio then erased the wrong recording. The page closes when its transcript is deleted, and a prompt's result opens only on the transcript it was asked for.
- Transcribe Again keeps its result when a line was starred before it, says so when a change made meanwhile stopped it, and moves line notes to the lines at the same moment. The page shows the new text even if you left it and came back during the run.
- Closing Chat while it is thinking and opening it again keeps the question and its answer, and renaming a speaker afterwards keeps the chat, the summary and the chapters. A page filtered by that speaker no longer goes blank.
- The player shows Play again when a recording ends, or when a call or unplugged headphones stop it.
- Title order, and search in Recently Deleted, go by the titles shown, and an open transcript follows a new title. The library's filter can be turned off at the largest text sizes, and Ignore This Phrase… switches a phrase back on if the list had it off.
- Removing a word, a snippet or an export rule from its own page can no longer close the app. A snippet file imported twice doesn't make pairs that are deleted together, and an export rule for ".mp4" works as soon as it is typed.
- Siri and Shortcuts ask for the unlock before they search, read, export or add to a transcript. Transcribe File, Start and Stop Dictation and Summarize Last Transcript could not run on iPhone and are no longer offered there.
- A model download keeps the screen on, and one cut off half way goes on from where it stopped. If it fails, the reason shows over Settings instead of staying hidden behind it.
- Trying an English-only model no longer changes the language to English for good.
- Turning a large iPhone to landscape or widening the iPad window keeps the open transcript, its sheets and its playback. Going back to a narrow window keeps the playback.
- The share sheet takes a recording with a dot in its name, such as a date, and leaves nothing behind when a share fails. A file shared before the introduction is transcribed when it ends.
- A dictation cut off by a call, or stopped while its model loads, is still written down, and no longer ends the one you start right after it.
- Live Captions work with Parakeet and Apple Speech, and when they can't start they say why and Try Again works. Translate to English is off for models that can't translate.
- Live Captions go on after headphones connect or disconnect and after a call, instead of standing still.
- Words said while the model was still downloading or loading could be missing from a recording's transcript, with nothing to say so. Parola now transcribes such a recording again from its audio once it is saved, and Transcribe Again is in the menu of every transcript that has audio.
- A recording on an iPhone with no space left went on without saving its audio. It now stops at once, keeps what was saved and says why.
- A recording no longer ends because the microphone is slow to come back when headphones connect or run out, or because one stretch of audio couldn't be read. If the microphone stays away, the recording waits, paused, and a notification says so. A recording that does break off keeps the lines already heard.
- The Lock Screen card counts from the first sound, and it and the widgets no longer show a running recording after iOS has closed the app. Marks and notes stay on their words when the microphone was away for a moment.
- Locking the phone right after Stop, or iOS ending a long transcription in the background, no longer leaves the recording or its automatic exports unsaved, and an automatic export that fails says so.
- With a model selected that can't record, recordings run on a Whisper model, and Settings says which one. Record from Control Center or the Action Button says to open Parola when the model still has to be downloaded over a limited connection, instead of waiting without recording.
- Chat replies and prompt results show headings, lists, checkboxes, tables and code instead of their Markdown marks, at every text size. VoiceOver reads the words without the marks.
- In a chat that came with a transcript from the Mac, a reply cut off for length says so under its text.
- Follow-up email, a new prompt, writes a short email from a meeting, a long one included. Share, on every prompt's result, hands it to Mail with the subject filled in, or to any other app.
- A snippet's text goes into a dictation exactly as you wrote it. Capitals and spoken punctuation no longer change it.
- A question typed in Chat and not sent is still there when you open Chat again for that transcript, and one that failed comes back to be sent again.
- The prompts' names in a transcript's menu and on their results follow the interface language.
- Copy, in the menu of a long press on a message in Chat, takes the whole message, with its headings, lists and tables as Markdown.
- Rename Speaker… in a line's menu names that speaker in all their turns or in that turn only.
- Speakers shows how long each person talks, and Merge Into… puts two speakers under one name. Keep Separate takes a merge back until you tap Apply.
- When the model you picked doesn't know your language, Settings offers up to two that do, the ones on the device first.
- Ignored Segments is now Ignored Phrases, as on the Mac.
- Settings ▸ About links the privacy policy and lists the licenses of what the app uses.
- Speech models stay out of the iCloud backup, and the introduction says how big a model is when it downloads later.
- Models on device shows downloads with Pause, repairs damaged models, and lets you choose the model to use.
- On the iPad, the library has its search field, and the open transcript's row can be read.
- Progress messages in the library, and the names of the export formats, follow the app's language.
- The Lock Screen's buttons fit in every language, and the widgets wear the app's green.
- A transcript's page shows the one-line summary Apple Intelligence wrote.
- At the largest text sizes, captions, failure messages, the player and Find are no longer cut.
- VoiceOver says which transcripts are pinned and which lines are starred.
- A red microphone in the library starts a recording with one tap, and + imports a file.
- Add Word, Add Rule and Add Phrase open what they add, and one left empty isn't kept.
- When microphone access is off, the recording page says so in the app's language and opens Settings.
- Pocket mode is offered on iPhone only.
- Summarize, first in the sparkles menu, writes a summary with action items and chapters on the device. It stands beside the transcript and the notes, and a tap on a chapter plays from there.
- A summary that came from the Mac shows on iPhone and iPad.
- A file that can't be transcribed, or that you stop, stays in the library instead of disappearing.
- A running file shows how far it is, with Stop, and says when its transcript is ready. The words appear on its page as they are read.
- You can leave a recording's page while it is being saved.
- Chat answers appear as they are written, and the keyboard's Send key sends.
- Models on device shows the models for speaker detection as they download, and a transcription that waits for them says so.

### Recording and meetings
- A FaceTime call counts as a meeting: Parola offers to record it, or records it when auto-record is on, and names the recording FaceTime.
- Upcoming meetings from the calendar: with the switch on in Settings ▸ Meetings, the Library lists today's next three meetings that have a call link or guests, or tomorrow's first once today has none left. Each gets a Record button ten minutes before it starts, and Parola asks to record it when it starts. If the meeting's call starts at the same time, you get one prompt, not two. Off by default.
- Link to Calendar Event…, in a transcript's menu and a Library row's, gives a recording the title of an event around the time it was made, and, with speaker names from the calendar on, offers the event's guests as names for the speakers. A title you typed stays unless you tick to replace it. It shows once a calendar switch is on in Settings ▸ Meetings.
- Speaker names from the calendar: with the switch on in Settings ▸ Meetings, a meeting recording keeps the names of the people invited to the event under way, and offers them first when you name its speakers. Choosing one who isn't in People yet adds them. Off by default, and the names never go into exports.
- Mute your microphone during a recording from the pill, the Stage, the menu bar item or the Recording menu. The recording goes on and keeps silence where you were muted; in a meeting only your side goes quiet.
- The recording pill has an Add Marker button beside Pause.
- Settings ▸ Shortcuts has three shortcuts that work in any app while a recording runs: pause or resume, add a marker, mute or unmute the microphone. Each is off with no key until you record one, and other apps get the keys back when the recording ends.
- A recording left paused for five minutes says so once, with Resume and Finish: in the window, on the recording pill, in the menu bar item, or in a silent notification when Parola isn't in front.
- A marker can carry a label picked from a short list: hold or Control-click the marker button on the pill or the Stage, or pick the label in the menu bar item or the Recording menu. The label becomes the flag's name in the transcript. The list is in Settings ▸ Microphone and starts with Decision, Action item and Question.
- Notes, on the Stage and in the Recording menu, opens a notepad beside the live text. Each line keeps the time you began it, and the notes are saved with the recording however it ends. Afterwards they sit in a Notes tab (⌥⌘4), where a click on a time plays from there. Search finds them, and the CSV and the Markdown you export yourself include them. Automatic exports leave them out, and so does Send To until you turn on Notes in a destination's settings.
- Change the microphone during a recording from the device menu on the Stage or the Microphone menu in the menu bar item. The recording stays in one file and in time: the moment of the switch is kept as silence. If the new microphone doesn't start, the recording goes on with the one it had and says so. When a meeting's microphone stops, the You lane offers your Mac's default microphone. The choice lasts for that recording only.
- A recording started while the previous one is still being transcribed saves that one at once, as before, and Parola now transcribes it by itself once the new recording is over, instead of waiting for Transcribe. Its library row says so while it waits.
- A microphone recording on Parakeet shows its words as you speak, as Whisper recordings do. The transcript is still written in full when you stop. Stream microphone in real time in Settings ▸ General turns it off.
- While you record, the Stage, the pill and the menu bar item say when the microphone, the call or the recorded app sends no sound, or the microphone sends only silence; the warning goes when sound comes back. Recording an app now picks itself up when its audio stalls, the output device changes or the Mac's audio restarts, and the stretch it missed is kept as silence so it stays in time with your microphone.
- The recording page's buttons light up under the pointer. Pause, Mute, Mark and Notes share one bar, with Stop beside it and Discard as a small trash button.
- Join & Record, on an upcoming meeting with a call link, opens the call and starts recording once the call starts, with the event's title and guests. Record stays there for a call Parola can't see.
- Copy Notice for Participants, in the Recording menu and the menu bar item during a call, copies a line for the call's chat that says you are recording.
- A recording of one app keeps its time when the app is quiet. After a silence, what the app played came too early, on top of your own words, and lines could go missing from the transcript.
- In a recording of one app, the last second or two of your side was cut off if the app had gone quiet before you pressed Stop. It stays now.
- The live text hears an app again after a silence. It could show only your side from then on.
- In a long meeting, your microphone stays in step with the other side to the end.
- A microphone that drops out of a recording for more than half a minute and comes back by itself no longer puts your words too early. The time it was away is kept as silence, so in a meeting your side stays in step with the other one.
- A meeting's live text goes on when the speech model fails for a moment. One failure used to stop it for the rest of the recording.

### Transcription
- Transcribe Link takes several links at once, one per line or separated by spaces, and so do a paste and a drop in the main window. They go into the Queue in order, each under its page's title, and one that fails doesn't stop the others. A full disk, a missing yt-dlp or a site's bot check holds the Queue until you resume it. The sheet says how many links it found, what isn't one, and how many you already have. A drop skips the ones you already have, unless Settings ▸ General says to transcribe them again.
- A YouTube playlist's address offers all its videos or only the first, and says how many there are before anything downloads. The address of a whole channel is turned down.
- Add a WhisperKit model folder of your own with Add Model… in Settings ▸ Local Models, by dropping the folder on that pane, or with `parola models add`. Parola copies it into Added Models in the models folder, lists it under Added by you in every model list, and never goes online for it. Remove moves the folder to the Trash. If a model folder you added is gone, dictation and live text use the default model, and Settings ▸ Dictation says so.
- Files added to the queue several at once go to the online service picked for files, as a single file does, and each queue row names the service.
- Transcribe Again can send the audio of a file or a link to an online service picked in its Model menu. A transcript made online offers Transcribe Again with the same service, and says so before it runs.
- A watched folder can send every file that arrives in it to an online service, chosen in the folder's options. Folders stay on this Mac unless you choose one.
- A watched folder's options can copy each new file to the Auto-Export folder, and write the AI summaries of its files there or not, whatever Settings ▸ Export ▸ Auto-Export says.
- A custom AI service can transcribe files once you name its transcription model in Settings ▸ AI ▸ AI Services, with a largest upload size that sets how big each part is. A server with no key gets none, and one on this Mac or your network is named as such where the choice is. Replies without word or line times still give a transcript, and Details says its timing is per segment or approximate.
- A custom AI service set up by your organization can transcribe files too, when its managed entry names a `transcriptionModel`; `largestUploadMB` sets the size of each part.
- Apple Speech transcripts have word timings when Word timestamps is on: the word highlight, click a word to play from it, word-level captions, and the confidence marks.
- Detect speakers works on Apple Speech transcripts.
- Cohere Transcribe 2.0 Nano, a new model in 14 languages, made the fewest mistakes in our tests, above all on Italian and on voices far from the microphone. It works on files and finished recordings, not on live text or dictation.
- Parakeet TDT Ultra is faster than Parakeet v3 and more accurate, and is the Parakeet offered for new downloads. Parakeet v3 stays for anyone who has it.
- With words in Custom vocabulary, or with `--prompt`, Whisper no longer gets the time of every word wrong. In quiet or noisy recordings that also lost lines or put them in the wrong place.
- A transcription opens on the page its text ends on. The lines come in with their times as they are heard, with the player and the start of an outline beside them. The name, the time left and Cancel stay at the top while the text runs, and the page is the same one when it is done. You can go to the Library meanwhile: the file has a row at the top of the sidebar that leads back.
- With Whisper the first lines of a long file show after about four seconds instead of twenty. The whole transcription takes as long as before.

### Working with transcripts
- Trim Audio…, in the Transcript menu and a row's menu, cuts parts out of a recording: the dead air before the first word and after the last with Trim to Speech, or any stretch in the middle. Cut from Recording… in the selection bar cuts the selected lines. The sheet plays the result before anything is cut. Lines, flags and chapters move with the audio, and the original stays in Recently Deleted for 30 days; Edit ▸ Undo or Restore Original, under the title, brings it back. A recording with video is cut where asked and its picture is encoded again, which can take several minutes for an hour of video.
- Transcribe Again keeps the transcript it replaces. Compare with Previous, in the Transcript menu and under the title, shows what changed word by word: side by side in a wide window, struck and tinted in one column in a narrow one, each side with its model, language and date. A click on a change plays it, and ⌘↓ and ⌘↑ step through the changes. Keep This One keeps either transcript; Edit ▸ Undo takes the choice back. Keeping the previous transcript asks first when the newer one has a summary, chapters, action items, chat, a translation, line notes, favorites or named speakers, and names what would be deleted.
- In a transcript with two or more speakers, a thin band under the player's track shows who speaks when, in each speaker's color. Pointing at it names the speaker, and with a speaker filter on, the other speakers' stretches fade. Full-screen video, the mini player and the player on iPhone and iPad show the band too.
- In full-screen video, a flag added with M or the flag button shows "Flag added" and its time over the video for a moment, without bringing the controls back. VoiceOver reads it out.
- Copy Time (⌃⌘C, in the Transcript menu) copies the playhead's time as 12:34, or 1:02:03 past an hour. A click on the time in the player does the same, and in full-screen video the key shows "Copied" with the time.
- Copy Flags as Timestamps, in the Playback menu, copies one line per flag: its time, then its name, the chapter it falls in, or the first words spoken there.
- Copy Timestamp, in a line's menu after Copy Segment, copies the time the line starts.
- Send To can create a note in Bear or add one to a folder in Apple Notes, by hand or when a transcript lands. Notes asks once to let Parola control it. A transcript too long for Bear's link is left out of the note, and the note says so.
- The column beside a transcript is drawn as Settings is: each section is a box of rows under its caption, and each speaker has a circle with their initials in their color. In dark, the transcript takes the same page color as the column.
- Speaker colors are easier to tell apart in light and dark, on the Mac and on iPhone and iPad, and the initials circles are brighter in dark.
- Name one turn alone: a click on a speaker's name offers All turns or This turn only, and This Is Me is there too.
- The Speakers sheet shows how long each person spoke, plays their voice and merges two speakers into one with Merge Into…. Undo takes the merge back.
- Two speakers joined under one name keep the person of the one that stays. The result could stand for the other one before.
- Hide personal data: names, phone numbers, street addresses, card numbers and words of your own become placeholders in what you export, copy, share or send. The Export sheet lists what was found, and Review… lets you leave some of it. Some can be missed, so look it over.

### Library
- The Library can show its entries as a grid of cards: View ▸ as Grid, or the grid button beside Sort. The grid and the list share one selection, so switching keeps what you picked.
- Labels have colors and a section in the sidebar. A new label takes the first of nine colors not in use; a label's right-click changes its color, renames it everywhere, merges it into another by giving it that name, or deletes it, each in one undo step. A click shows the label's transcripts, and transcripts dropped on it get the label. Rows and cards show labels as dots, with the names in the tooltip. Labels also go out to Bear as tags, to webhooks, and to and from the library's CSV file.
- Delete Audio… works on several selected library rows at once. One confirmation says how many transcripts lose their audio and how much space that frees; the transcripts stay.
- File ▸ Export Library as CSV… writes every transcript, or two or more selected rows, to one CSV file with its title, date, kind, summary, notes and speaker turns. Dictations stay out. File ▸ Import Meetings from CSV… reads that file, or another app's export with id, title and created columns and commas, semicolons or tabs between fields, and adds each row as a transcript without audio. A sheet counts what comes in and what is skipped, then shows the import's progress with Cancel. A row imported before is never added twice, and imported meetings start no AI work of their own.
- Keep only the transcript, in Settings ▸ General, deletes the audio of each new recording or file from the library a day after it's transcribed. Until then Details shows when it goes, with Keep Audio. Off by default. Audio stays when the run translated, when the transcript has no words, when Parola read part of the audio as silence or guessed the language, and for takes brought back after a crash, a recording transcribed later because a new one stopped its transcription, anything transcribed again and takes whose Auto-Export didn't finish.
- The sidebar's icons sit in one column, so the Meetings icon no longer runs into its label, and the people's circles line up with them.
- Statistics has one choice for the whole page: Week, Month, Year or All. The figures, the chart, the kinds, the models and the records all follow it.
- Quick Search shows a film strip beside a video and a link beside a web video, as the Library does.
- Delete audio after, in Settings ▸ General, deletes a recording's audio 30, 90 or 365 days after it was added and keeps the transcript. It is off by default, counts for recordings transcribed from this version on, lists what would go and asks first. Pinned recordings, ones with favorites, ones you choose Keep Audio for and ones Parola can't be sure it transcribed in full keep theirs.

### General
- On the Mac, the introduction is one moment instead of five pages: the mark rises, its bars become a timeline, and a voice is written down as it speaks. Get Started opens the Library.
- The Library suggests the more accurate model on a small card, with Download and Not Now. The model downloads while you use the app, Apple Speech does the writing until it's here, and then Parola uses the new one.
- Desktop widgets: Last Transcript opens your newest transcript, Record starts a recording and shows its clock while it runs, and Today shows the words you dictated and the audio you transcribed today. Settings ▸ General can keep titles out of them.
- A short tip points out a recent feature the first time you come across it: muting or changing the microphone and labeling markers during a recording, Copy Time, the library's grid and the speaker band. One a day at most, and none on the first day. Settings ▸ General turns tips off or shows them again.
- The Supertonic voices for Read Aloud need one new download (about 172 MB) after this update.
- The German and Portuguese Pocket TTS voices for Read Aloud no longer have a sample to play before you download them, because the license of their recordings isn't stated.
- Parola can install updates by itself when you quit it: Install updates automatically, in Settings ▸ General ▸ Updates. Off by default.
- When something fails for a reason Parola doesn't know, or an AI service stops partway through an answer, the message says so in plain words and what to try, in your language. It used to show the system's or the library's own text, as did moving to Applications, watching a folder and setting up the link tools.
- After an update, Parola shows once what is new, in a few lines. Help ▸ What's New in Parola opens it again.

### Command line
- `parola --version` and `parola-mcp --version` show the build number and the commit the tool was built from as well as the version. When the Parola app on the Mac is a newer build, `parola` says so in one line on stderr (never with `--mcp`).
- Settings ▸ MCP & Automation can install a `parola` command in `~/.local/bin` that runs the tool inside the app, so it updates with the app. The row says whether that folder is on your PATH, and Remove takes the command away.
- `parola transcribe` shows how far a file has got while it is transcribed, when the file's length is known. In a log or a pipe, every progress bar prints a line at each 10 % instead of redrawing one line, and under `--mcp` the `transcribing` events carry a `fraction`.
- `parola transcribe --save-to-library` adds the transcript and its audio to the library as an entry, filed in `--folder` when given, and prints the entry's id.
- `parola app <command> [json]` sends a command to the running Parola over its automation bridge and prints the reply as JSON. `parola app --list` lists the commands, each with a one-line summary.
- `parola app transcribe` queues files in the running Parola with their own language, model, export formats and export folder. With `--wait` it follows them with a progress bar, prints each file's library entry and exports, and exits with 1 when one fails or Parola refuses one, which it names. `parola app transcribe --wait` says when Parola is waiting for an answer to its question, instead of sitting silent.
- On a Mac with a managed configuration, `parola` and `parola-mcp` no longer accept an environment variable in its place, so the features your organization switched off stay off.
- `parola library search`, `show` and `export` find, print and write the transcripts in your library, and `parola ask` answers a question across them with Apple Intelligence on this Mac and lists its sources. They work with Parola open or closed.
- `parola words` and `parola snippets` list, add and remove words and snippets. Adding and removing go through the running app, so its automation bridge has to be on.
- `parola transcribe --diarize` shows a bar while the models for speaker detection download.

### Automation
- The first `parola://` link after a launch that would start a recording, a meeting or dictation asks you first, so a web page can't make Parola listen on its own. The answer holds until you quit Parola or take it back in Settings ▸ MCP & Automation, and the Record widget never asks.
- More `parola://` links: `search?q=`, `settings?pane=`, `meeting`, a `title` on `record` and `meeting`, and `open?entry=…&tab=summary`. [docs/links.md](docs/links.md) lists them.
- The automation bridge's `startBatch` and `addBatchFiles` take a language, a model, export formats and an export folder for the files of that call, and leave your settings alone. Those files run on this Mac, and their Queue rows show the choices.
- A program on the automation bridge can wait up to ten minutes for your answer to the question about recording and files with `waitForAutomationConsent`, instead of sending its request again until you answer.
- The bridge's `getBatchJobs` says how long each running file has been transcribing and about how long it has left, and how long each finished one took.
- The bridge's `getBatchJobs` names the online service each file's audio goes to, with `online` true for that row. `parola app transcribe` shows the name beside the file and in its summary.
- `parola_transcribe` no longer replaces a file that is already at `output_path`: the call fails and says so. Pass `overwrite: true` to replace it.
- `parola mcp --allow <folder>` keeps the files the MCP tools read and write inside the folders you name, and turns off deleting and changing settings. The tools that change library entries, words and the selected model are off too unless you add `--allow-edits`. [docs/mcp.md](docs/mcp.md) has an example.
- The bridge's `setAIServices` asks you first when a program adds an online service or changes where one sends your audio or transcripts, and names the host. Renaming, reordering and removing services asks nothing.
- New MCP tools rename a library entry, set or clear its labels, move it to a folder, add a line to its notes, and list, add and remove words. Each call changes one entry or word through the running app, and none deletes a recording.
- Settings ▸ MCP & Automation shows the settings block for the program you pick. Codex gets its own; the one shown before didn't work there.
- Settings ▸ MCP & Automation connects Claude Code, Cursor and Codex to Parola with one button, and removes them again. Parola keeps a copy of the program's settings file before each change.
- Keep transcripts in the Library, in Settings ▸ MCP & Automation, saves what a connected program or the `parola` command transcribes. `--no-save-to-library` leaves one run out.

### Improved
- When a speech model or the speaker detection fails, Parola says what you can do, such as downloading the model again, closing some apps or picking another model, in your language. The message used to end in a library's English error text. The command line still prints that text after the plain sentence.
- File transcription and Qwen3.5 4B run in a separate process. Its memory goes back to the Mac when their models unload, and if it crashes, only the jobs it was running fail and can be retried.
- Buttons, small menus and links across the app light up under the pointer, floating panels included.
- The scroll bar of the library, Dictations, the queue and Recently Deleted stands at the window's edge, not beside the text.
- Date titles in the library scroll away with their rows.
- Outline rows are a short first sentence, or end in "…" when cut.
- The text of a transcript starts at the same place in Segments, Paragraphs, Summary and Chat, with even space around each segment.
- The recording page says when the microphone is muted, and "SAVING" while a recording finishes.
- Settings: Meetings and Dictation have titles for their sections, the Storage rows line up, and several descriptions read more plainly.
- Search results, folder labels, the sidebar and Statistics are better aligned.
- Lists in Settings are quieter: a row's buttons and the boxes around its fields stand out when you point at them, and an empty list shows an example of what goes in it.
- Settings are easier to read: shorter notes in plain words, the settings most people need first in each pane, and rarely used ones behind a fold. Customization is now Appearance, Record Meetings is Meetings, and Ignored Segments is Ignored Phrases.
- The Settings list has 18 rows instead of 26, and a control at the top of a page switches between the parts that share it: Words and Snippets; Watched Folders and Links; Export Presets, Batch Export and Auto-Export; AI Services and Prompts; Transcription Defaults and Ignored Phrases. Updates and Advanced are in General. The search finds each part by its old name.
- The Settings window shows each pane's name and what it is for in its title bar, without the empty band.
- Downloads of models and voices go on from where they stopped after a pause, a lost connection or a quit. They run one after the other beside other work, and show size, speed and time left. On a hotspot or a limited connection they wait for Wi-Fi, unless you press Download Anyway.
- The models that tell speakers apart come down beside the other downloads, with their size, Pause and Cancel, and a transcription that waits for them says so. They used to arrive unseen, so the first one with speakers seemed to hang.
- A voice or a language model left unfinished is listed in Settings ▸ Local Models with Resume and Delete.
- Settings ▸ Local Models starts with the models on this Mac, recommends one, and says what each is used for and how fast it was. Unused ones are offered for deletion.
- A damaged model can be repaired without downloading all of it again.
- The Export sheet groups its options into the file, the text and the times. Options that only move times show once timestamps are on.
- Sheets and option popovers are laid out like Settings: what belongs together is in one box, a line runs between the rows, and names are on the left with their controls on the right.
- A transcript's Details list the entry first, then how it was transcribed, then the counts, with a line between rows.
- VoiceOver opens a transcript with one press, reaches the controls of Live Captions and the recording pill, and says when a transcription, a summary or an answer is done.
- Back returns to the transcript you came from in the list.
- The library's pages share one order: recent recordings, folders, what you pinned, then the dates. Lines run only between rows, and dates and lengths end at the same edge.
- The queue's buttons are grouped by what they do, and the menu that picks the folder sits beside the sentence it changes.
- On the Dictations page, History and Saved stay in one place. Each dictation shows more of its text, with the time on the right.
- The Library page shows one row of folders, so what you pinned stays in view. Show All brings the rest, and the page remembers it.
- Search results have their title and filters where the library has them.
- In Recently Deleted, dates and the days left end at the same edge, and Sort names the order you chose.
- Chat says which model answers, and its suggested prompts stay within the text column.
- The figures in Statistics are cards like the library's, with lines between the records.
- A summary says who wrote it and asks you to check names and numbers, on its page and in the inspector.
- Send To and exports show that they are under way and say when they are done, with the way to the file. A send that fails says so on any page, and so does one that Parola tried again later.
- You can leave Transcribe Again while it runs. Its row in the sidebar leads back to it, and a notice says when the new transcript is there.
- A notification tells you when a transcription fails, the queue stops or a video with subtitles is ready while you are in another app.
- A queue that waits for Resume shows the pause sign in the sidebar, and Translate To says which transcript is being translated when it can't be used yet.
- While a file is transcribed, lines that write themselves stand under the newest words, so the page doesn't look finished before it is.
- While a file is transcribed, more of the last words stay in sight each time the page moves up.
- A long title no longer fills the page of a running transcription: once the text has moved under it, it takes one row.
- A line under the title shows how far a transcription has got, and Cancel looks like a button.
- The player shows how much of the recording has been transcribed, as a lighter part of its track.
- When a transcription is done, its page says so for a moment, and how long it took.
- Ask Library understands days and periods, your last recording and follow-up questions, and finds an answer in a recording of another language.
- Ask Library names anything in an answer that isn't in your recordings.
- Chat finds the right lines in long transcripts.

### Fixed
- Parakeet in the `parola` command and the MCP server, and the online transcription services, hear both channels of a stereo file. Before, only the left one was transcribed, so a person recorded on the right was missing.
- Chinese and Japanese text no longer gets spaces that don't belong there: after Detect speakers or splitting or merging lines, on the transcript page, in dictations, captions, Copy Transcript, exports and merged translations. Search shows the words around a match in such a text.
- When a dictation fails or Parola can't use the dictation key, the pill shows the whole reason. It used to cut it short.
- With Include clipboard on, a password copied from a password manager is no longer sent along to the dictation cleanup model.
- The dictation pill no longer draws "Listening" and its Stop button twice while it grows for the first words or a note.
- With Fn alone as the dictation key, Fn pressed with a media key no longer starts a dictation.
- Summary chapters made with Apple Intelligence land at the right times.
- A summary that a local model writes in Italian, Spanish, French, German, Dutch or Portuguese no longer loses its chapters and action items when the model translates their headings.
- Renaming a speaker renames them in the summary's action items and in the ones Find Action Items lists, also when the name is given while they are being written.
- "Chapters" and "Action Items" follow the size and typeface of the rest of the summary.
- Naming a speaker as a new person no longer gives the name to a speaker of another transcript, or of a transcript run again, opened while the person was being added.
- Rename Speakers, Transcribe Again and the other sheets and questions about a transcript no longer act on another one opened meanwhile, and a line or a title you were still editing is saved to its own transcript.
- When an online transcription service answers with a redirect to another host or to plain http, Parola no longer sends the audio on there. The file fails with a message naming both addresses.
- An AI service that answers a request with a redirect to another host no longer gets your transcript sent on there.
- A reply that an AI model cuts off for length, or that its service stops partway, is no longer used as if it were whole. Dictation keeps your words as spoken, and prompts, summaries, chapters and translations say what happened. A chat keeps the part that came before a cut and says so.
- Long summaries and prompts on a slow model no longer fail while the model is still working.
- Audio that an online transcription service is slow to answer for is no longer sent a second time, which could be charged twice. The file fails with a message instead.
- A watched folder's export to the Auto-Export folder, made without a library entry, no longer marks the file with the audio file's full path, which sync could carry to iCloud. A file exported before this gets one numbered copy the next time that audio file is exported.
- Settings ▸ Meetings no longer lists a macOS service under "Using the microphone now" whenever something plays.
- A recording that fills the disk stops at once and says the disk is full. What was saved until then is kept.
- One failed step in the live transcription no longer ends the recording. It goes on, and if words were missed, the recording is transcribed whole when you stop.
- A model download whose connection drops goes on from where it stopped, also on a later try, instead of starting the file again.
- Importing a snippet file again after editing one of its triggers no longer makes two snippets that are deleted together.
- With "Name meetings after the calendar event" on, a recording no longer takes the title of a colleague's meeting that you only see on a shared calendar.
- A Transcribe Again that fails, for example on an online service with no key, keeps the transcript open and says why in a notice, instead of going to the Library with "Something went wrong". A failed Transcribe Again says the earlier transcript was kept, where it said the file has no transcript, and names the transcript by the title the page shows.
- Delete in Recently Deleted and in the dictation history takes only the selected rows still on the page. Rows hidden by a search used to go with them, in Recently Deleted for good.
- A chat question whose reply comes after you left the Chat tab or opened another transcript is kept with its reply. Both used to be lost, at once or at the next question.
- With Segments filtered to one speaker, renaming that speaker from another tab no longer leaves the page blank.
- Transcribe Again while a file or a link is being transcribed waits for it to finish, and says so. It used to stop the file or the link without a word.
- A recording that starts during a Transcribe Again no longer drops it: the transcript is run again after the recording, with the model and language you picked.
- A Transcribe Again that fails after you opened another transcript no longer replaces that one with an error in the Library. A notice names the transcript that failed, with Retry.
- The recording shortcut and the Start Recording action in Shortcuts, used while the last recording is still being saved, start the new one as soon as that is done. They used to do nothing, and Shortcuts said it had worked. The action now fails with the reason when no recording can start.
- When the model's download fails while you record, the Stage says so and that the recording goes on. It used to stay at "Downloading" and the last percentage.
- Cancel while a recording finishes no longer saves a transcript with parts missing, when the recording had begun before its model was ready. The recording is saved without a transcript, and a notice offers Transcribe.
- Scrolling a transcript is smoother.
- Search Everything (⌘K) shows the right keys for its Go to commands, ⌘1 to ⌘7 instead of ⌥⌘1 to ⌥⌘7.
- The headings in the model lists (Fastest, Highest accuracy and the rest) follow the interface language.
- About twenty texts that stayed in English follow the interface language too, among them "Video hidden", the tags on the models in Settings ▸ Local Models and the color names in Settings ▸ Appearance.
- Parola's actions in Shortcuts follow the interface language: their names, descriptions, questions and answers, on the Mac and on iPhone and iPad. So does the warning before two people are merged.
- Editing a transcript line, or replacing text in it with Find, keeps the word timings of the words you didn't change, so the karaoke highlight stays in step.
- A line edited while its transcript is being translated no longer gets the translation of its old text.
- On iPhone and iPad, the introduction asks whether to download a model over a limited connection while the model screen is still showing, and moves on once you answer.
- On iPhone and iPad, pressing Play highlights the line being played and brings the transcript to it at once, then keeps following. It no longer takes a tap on a line to start.
- A file transcription no longer slows down and says "Slowed down during your call" when no call is on. A call now needs an app that uses the microphone and plays sound, so a macOS service that keeps audio input open doesn't count.
- Retry on a watched-folder file that failed runs it where its folder sends files, on this Mac or the folder's online service, and no longer on the service picked for files you open.
- A meeting's full transcription now writes its Auto-Export files, the copy of the recording included. Before, they were written only when the full transcription didn't replace the live one.
- A warning alert is titled for what failed. "Parola kept the audio" no longer comes up as "Couldn't save to your library", and dictation, translation, favorites, flags and Delete Audio each get a title of their own.
- Switching Read Aloud between two kinds of downloaded voice no longer waits for the old voice to finish a sentence that won't be played.
- A list of yours that Parola can't read, such as snippets or Words after going back to an older version, is left as it is instead of being replaced by an empty one.
- Fixed a way that recording an app could hang when the output device changes its sample rate mid-recording.
- An app recording no longer plays at the wrong speed when the output device changes its sample rate just as the recording starts or reconnects.
- Sound that plays only in the right channel is recorded. Before, a Mac audio or app recording kept the left channel alone, and such sound came out as silence.
- An MCP client or a program on the automation bridge could read, change or permanently delete a `.parola` document outside the library by putting a path in an entry id. Such an id is refused.
- The bridge's `purgeEntry` permanently deleted a transcript that was still in the library, with no way back. It takes only one that is in Recently Deleted.
- A `parola://open` link with a time no longer starts the recording that is already open when the transcript it names is in Recently Deleted or slow to open.
- With Dictations picked in the sidebar and a transcript open, the search field keeps what you typed when the results come up.
- `parola_select_model` refuses a name that isn't a model, instead of passing it on to Parola.
- `parola_open_app` opens only Parola. It opened any app whose bundle id it was given.
- The last fraction of a second of a long 16 kHz mono file is transcribed too. The app could leave it out.
- A transcript opened in its own window shows the favorites, line notes and speaker names you just changed. It could show them as they were before.
- Quitting just after a file was transcribed, while its audio was still being copied into the library, lost the transcript. Parola now waits for the copy, for up to 30 seconds as it does for a recording, and a file that needs longer comes back at the next launch.
- When a meeting's full transcription replaced the live one, the chat, summary, chapters and action items you had made in the meantime were deleted. They stay with the new transcript now.
- Files and links waiting behind a recording or another transcription were forgotten when you quit. At the next launch the files are in the Queue, and the links start on their own. Whatever waits in the Queue keeps its folder too.
- A note added to a line while Transcribe Again was running ended up on another line of the new transcript. It is cleared with the line it was on, like the notes that were there before.
- While a video is converted before its transcription, the page says "Preparing" and the file's name. It used to say that the model was loading, for as long as the conversion took.
- After a link has downloaded, the page says that it is being prepared, and the time elapsed goes on. It used to start again from 0:00 and still say "Downloading".
- Scrolling a transcript in Segments no longer lights up every line that passes under the pointer: the line it stops on shows its buttons.
- The Queue has one name. A watched folder's notice, its options, the search field and the notification at the end still called it "Batch".
- The Queue's buttons and notices stay whole when the export column is open.
- The speaker chips above the segments wrap, so every speaker shows.
- Long titles no longer stretch the menu bar menu.
- A file dropped on the window while another is being transcribed says that it starts when that one ends. It used to wait without a word.
- Near the end of a long file, the progress no longer switches back and forth between the percent and "Finishing…".
- When a speech model fails on a piece of a recording, or a file ends early, the transcript says that part of the audio is missing. It used to be left out without a word.
- Keep Audio is remembered after you quit Parola.
- The Email cleanup style no longer adds a subject line, a greeting or "[Your Name]".
- Dictation History no longer keeps the word that sends a message.
- The default model no longer changes when the disk with the models folder isn't connected.
- Cancelling a transcription no longer stops a model download.
- Ollama models that run online count as an online service, so Parola asks before it sends them text.
- The names of the ways the dictation shortcut works follow the interface language.
- Parola no longer crashes in small windows on macOS 27.0, or hangs there when a recording is stopped right after it starts.
- VoiceOver can read and flip the switches in Settings and in the sheets.
- Corrected texts in Italian, Spanish, French and German.
- VoiceOver finds each side of a meeting on its own lane while recording.
- Ask Library answers a greeting or a thank-you as one, with questions to ask, instead of searching the recordings for "hello".
- Quitting while Parola transcribed, translated, exported, sent something or burned subtitles ended that work without a word. Parola now asks first.
- An edit, a summary, chapters or a chat that couldn't be saved, on a full disk for example, looked saved. A notice now says so, and Retry saves an edit even after you left the transcript.
- A prompt's answer was lost when you opened another page before it came. It now waits behind a notice with Show. A summary, chapters or action items that fail after you left say so too.
- Burning subtitles replaces an existing video only when the new one is whole. A crash or a force quit could leave half a video under its name.
- A recording stops before the disk is full, and Parola says why. It used to go by the free space it read at the start, so a disk that filled up during a recording went unnoticed.
- Parola records when its library is on a disk other than the Mac's own; it said there was no room.
- In a meeting, your microphone stays in step with the other side after a pause.
- When the disk is full, Parola no longer says a recording was saved to the library when it wasn't. It says the recording is kept and offers it at the next launch.
- The page of a recording that couldn't be saved says so. It could say that the recording is in your library.
- Quitting in the minutes after a meeting's Stop left its rough live text in the library for good. Parola now finishes the full transcription at the next launch. If the text was edited or translated meanwhile, no model for its language is on this Mac or the audio was deleted, the transcript says that it is the live text, and Transcribe beside it runs the full transcription while the audio is there. It asks before it replaces text you changed.
- On iPhone and iPad, a recording begun before the model was ready is transcribed again as a whole after you stop. When the app is closed before that is done, the transcript now says that a part is missing, with Transcribe Again beside it.
- When a recording's live text stops, Parola says only that, also in the floating panel. It could say at the same time that the live text was running behind, even after you stopped.
- Parola makes its models folder again when you delete it in the Finder. It used to say that the disk isn't connected until the next launch.
- A Whisper model brings its tokenizer along, so its first transcription works offline too.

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
