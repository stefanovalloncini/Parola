# Summaries and questions

Parola can write a summary, find who has to do what, and answer questions about one recording or many. An AI writes all of it, so check names and numbers before you pass them on.

## One recording

Open a transcript and click **Summary** at the top, then **Summarize**. You get a short text and chapters you can click. For a meeting, look into **Options…** first and set **Style** to **Meeting**. Then the summary lists what was decided, what is still open, and who does what by when.

![A summary with its chapters, and the action items in the column on the right](../../site/src/assets/shots/summary-light.png)

**Chat**, next to it, takes questions: "What did Anna say about the budget?"

**Ask AI** in the toolbar has ready-made requests, such as **Find Action Items** or **Follow-up email**. In a narrow window it's inside the **…** menu. You can write your own under Settings ▸ AI ▸ Prompts.

From the action items on the right, **Add to Reminders…** puts the ones you choose in Apple's Reminders.

## Many recordings

**Edit ▸ Ask Library…** (⇧⌘A) asks across everything you've recorded: "What did we decide about the launch?" Each answer has small numbers; click one and the recording opens at that line.

![Ask Library with a question about a video, the answer, and under it the recording it comes from](../../site/src/assets/shots/ask-library-light.png)

Parola first looks for the words of your question in what was said and gives the AI the passages it finds. So ask with the words people used. If it finds nothing, try others.

The more recordings a question covers, the harder it is. Narrow it with the button beside the field: a folder, a person, the last days. Or select a few recordings in the Library and choose **Ask About These…** from the right-click menu.

## Which AI does it

Settings ▸ AI ▸ AI Services has three kinds.

- **Apple Intelligence** is what you get if you change nothing. It runs on your Mac. It's fine for summaries and for finding one fact in one recording. Don't expect much when an answer has to be put together from several recordings, and it refuses some topics altogether.
- **Qwen3.5 4B** also runs on your Mac, after a 2.7 GB download. Your Mac needs at least 8 GB of memory.
- **Your services** are online ones such as OpenAI or Anthropic, with your own key, or a program like Ollama. Ollama counts as online too when it is on another computer or runs one of its online models. A larger model does better with questions across many recordings. An online service gets the text of the transcript, never the sound, and Parola asks before the first time.

Under **Which AI does what** you choose for each task, so summaries can stay on the Mac while **Library questions** go to a larger model.

If no online service may ever get your transcripts, turn on **Keep AI on this Mac**. If you want an online model but not with everyone's names in it, **Hide personal data from online services** swaps names and numbers for placeholders on the way out and puts them back in the answer. It misses some.

## Titles

After each transcription, Parola writes a short title and one line for the Library. A file you gave a name keeps it. The AI title is for recordings and for names that say nothing, like REC_0001. To have it always or never, change **Show the AI title** in Settings ▸ General.

## What can go wrong

- **"Apple Intelligence is still preparing its model."** macOS is still downloading it. Give it some time.
- **"Apple Intelligence wouldn't answer this request."** Apple's model turns down some subjects, even in an ordinary conversation. Another model may answer it.
- **Part of a summary is missing.** When the model refuses a passage, Parola sums up the rest and says which minutes it left out.
- **The answer sounds sure and is wrong.** Every model does this sometimes. Follow the small numbers in an Ask Library answer to hear what was really said.
