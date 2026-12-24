# Choose a speech model

The model is the part that turns sound into words. You can go a long way without changing it. Change it when there are too many mistakes, or when it's too slow.

## Which one

| Model | Good for | Size |
| --- | --- | --- |
| **Apple Speech** | Starting out. Built into macOS. | no download |
| **Whisper Large v3 Turbo** | Most people. Fewer mistakes, about 100 languages, and mixed languages in one recording. | 1.6 GB |
| **Parakeet TDT Ultra** | Speed, and Macs with 8 GB of memory. 25 European languages. | 630 MB |
| **Cohere Transcribe 2.0 Nano** | People far from the microphone. 14 languages. Files and finished recordings only. | 590 MB |
| **Whisper Large v3** | Recordings where Turbo isn't good enough and time doesn't matter. Needs 16 GB of memory. | 3 GB |

If you don't want to think about it: take the one Parola suggests on the card in the Library. It looks at your Mac's memory and your languages.

The small Whisper models (Tiny, Base, Small) are quick to download but make many more mistakes.

## Get one

1. Open Settings ▸ Local Models.
2. Click **Download** beside a model. You can go on working meanwhile. If the connection drops, the download goes on from where it stopped.
3. Choose it as **Default model** in Settings ▸ Transcription ▸ Transcription Defaults, or from the small waveform button at the top of the Library.

![Local Models in Settings: the models on this Mac, and under them the ones to download](../../site/src/assets/shots/models-light.png)

After the download a model works without the internet.

To see whether it's better, try it on a recording you know: **Transcript ▸ Transcribe Again**, then **Compare with Previous**.

## How they differ

On clean speech the good models are close. In [our measurements](../accuracy.md), on people reading aloud in English, Apple Speech got 3.8% of the words wrong and Whisper Turbo 2.8%.

They come apart on hard recordings. When Italian and English took turns, Apple Speech got 19% wrong and Turbo 2.3%. On an English recording made far from the microphone, Turbo got 25% wrong, Parakeet Ultra 19% and Cohere 13%. With the same voice close up, Turbo got 4%. So if you can put the microphone closer, do that before you change models.

Over all the files where we ran the three side by side, Cohere got 7.4% wrong, Ultra 7.6% and Turbo 9.6%. Cohere is ahead on Italian. On clean English, Turbo and Ultra are a little better.

Every model also makes things up now and then, mostly over silence or music: a "Thanks for watching!" that nobody said. **Add Suggested Phrases** in Settings ▸ Transcription ▸ Ignored Phrases takes the usual ones out of new transcripts.

## A different one for dictation

Dictation and live text need a quick answer more than a perfect one. You can give dictation its own model in Settings ▸ Dictation. Cohere can't do either, so Parola uses another model there.

## Online transcription

If you have an account with OpenAI or Groq, you can add it under Settings ▸ AI ▸ AI Services and pick it as the model for files. Then the sound of each file goes to that company. Recordings, meetings and dictation stay on your Mac either way.

## Your own model

If you have a Whisper model converted for WhisperKit, **Add Model…** in Settings ▸ Local Models takes its folder. [Speech engines](../engines.md) lists the files it needs.
