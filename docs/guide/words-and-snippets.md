# Words and snippets

## Names it gets wrong

If Parola writes "post gress" and you mean "Postgres", teach it once.

1. Open Settings ▸ Words and Snippets ▸ Words and click **+**.
2. Type what Parola writes on the left, and what it should write on the right.
3. Under **Applies To**, choose dictation, transcripts, or both.

![The list of words in Settings: what Parola hears, what it writes, and a star on one of them](../../site/src/assets/shots/words-light.png)

From then on the word is replaced in everything new. Transcripts you already have stay as they are; for those, use [Replace](correct-a-transcript.md#fix-the-words).

While you dictate with a Whisper model, these words are also given to the model beforehand, so it's more likely to hear them right in the first place. The ones you star go first. For files and recordings, **Custom vocabulary** in Settings ▸ Transcription ▸ Transcription Defaults does the same: names separated by commas, for Whisper only.

**Paste a List…** takes many at once, one per line, such as the names of your team.

Be careful with short, common words. If you replace "cart" with "Kart", it happens every time someone says "cart".

## Words it learns from you

When you correct a word right after dictating it, Parola adds the pair to the list and says so. If it learned the wrong thing, click **Undo** in that notice, or delete the entry later. To stop this, turn off **Learn from my fixes** on the same page.

## Longer texts

A snippet is a few words you say that become a longer text.

1. Open Settings ▸ Words and Snippets ▸ Snippets and click **+**.
2. On the left, type what you'll say, such as "my address".
3. On the right, type what should appear. It can have several lines.

The **Insert** menu puts in things that change, such as today's date or what's on the clipboard.

Snippets work in dictation only, and go in exactly as you wrote them. Choose words you wouldn't say by accident: with "address" alone, you could never dictate the word address again.
