# Accuracy

How many words Parola gets wrong on public recordings with known transcripts, per model, on one Mac. Everything here comes from [`bench/`](../bench) and can be run again by anyone (see [How to reproduce](#how-to-reproduce)). This page is written by `bench/bench.py report` from the results in `bench/results/`; it is not edited by hand.

Lower WER (word error rate) is better. Speed is audio length over wall time: 20× means a minute of audio took three seconds. Every model measured here runs on the Mac itself; online transcription is not measured.

Not measured, because the model was not installed on the test Mac: Parakeet TDT 0.6B v3.

## Quick set

The repository keeps 6 recordings under [`bench/quick`](../bench/quick), 9 minutes in all: two in English (LibriSpeech test-other, 5 readers each) and two in Italian (FLEURS, 6 sentences each), each with a 10-second silence in the middle, and a copy of one of each with six-talker babble at 10 dB SNR. They run with no download.

Measured on 2026-12-02 with Parola 0.1.0 (commit `3175ab8`, release build of the `parola` CLI) on Apple M5, 4 performance + 6 efficiency cores, 16 GB, macOS 27.3.
Speed figures were taken on a busy Mac: other builds ran during 3 of 45 runs (1-minute load average up to 4), so an idle Mac will be somewhat faster.

| model | English | Italian | English with babble, 10 dB | Italian with babble, 10 dB | speed |
|---|---:|---:|---:|---:|---:|
| Apple Speech (system) | 4.9% | 4.4% | 31.6% | 9.1% | 104.0× |
| Distil Whisper Large v3 | 5.2% | – | 19.4% | – | 19.3× |
| Parakeet TDT 0.6B v2 | 3.1% | – | 10.7% | – | 217.3× |
| Whisper Base | 12.4% | 18.1% | 43.9% | 34.3% | 69.5× |
| Whisper Large v3 | 3.4% | 3.7% | 13.3% | 5.6% | 4.6× |
| Whisper Large v3 Turbo | 3.1% | 4.4% | 30.6% | 10.5% | 12.5× |
| Whisper Small | 6.4% | 8.1% | 30.1% | 15.4% | 21.3× |
| Whisper Tiny | 19.3% | 32.1% | 52.6% | 57.3% | 94.0× |
| Whisper Tiny (English) | 25.8% | – | 48.5% | – | 78.4× |

What went wrong beyond word errors:

- Apple Speech (system), `en-1.babble10`: 6 words in a row that are not in the true text at 0:32.
- Parakeet TDT 0.6B v2, `en-1.babble10`: 6 words in a row that are not in the true text at 0:35.
- Whisper Base, `en-1.babble10`: 8 words in a row that are not in the true text at 0:49.
- Whisper Large v3 Turbo, `en-1.babble10`: 32 words in a row that are not in the true text at 0:27.
- Whisper Tiny, `it-1.babble10`: 6 words in a row that are not in the true text at 1:39.
- Whisper Tiny (English), `en-2`: 50 words left out at 0:35–0:50.

## Full set

Built from the corpora by `bench.py build full`: read English and Italian, a file that switches between the two, a 50-minute file with silences of 20 to 60 seconds, two meetings, and copies of one English and one Italian file with noise, reverb, a far microphone, music, a telephone band, clipping and a very low level. The files stay out of the repository.

Measured on 2026-12-02 with Parola 0.1.0 (commit `3175ab8`, release build of the `parola` CLI) on Apple M5, 4 performance + 6 efficiency cores, 16 GB, macOS 27.3.
Speed figures were taken on a busy Mac: other builds ran during 59 of 246 runs (1-minute load average up to 49), so an idle Mac will be somewhat faster.

| | Apple Speech (system) | Distil Whisper Large v3 | Parakeet TDT 0.6B v2 | Whisper Base | Whisper Large v3 | Whisper Large v3 Turbo | Whisper Small | Whisper Tiny | Whisper Tiny (English) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| English, read (LibriSpeech test-other) | 3.8% | 4.5% | 3.0% | 9.0% | 3.0% | 2.8% | 5.2% | 12.6% | 10.2% |
| Italian, read (FLEURS) | 3.6% | – | – | 16.1% | 1.9% | 2.0% | 6.8% | 29.3% | – |
| Italian and English in turns | 19.0% | – | – | 29.4% | 31.9% | 2.3% | 11.8% | 38.0% | – |
| English, 50 minutes with four long silences | 4.0% | 5.2% | 2.3% | 10.2% | 2.5% | 3.3% | 6.3% | 14.2% | 13.8% |
| English meetings (AMI, headset mix) | 21.0% | 21.6% | 19.7% | 25.9% | 23.5% | 22.0% | 24.5% | 29.4% | 28.2% |
| English en-ls-1: clean | 6.9% | 8.1% | 5.4% | 12.5% | 4.8% | 4.0% | 7.9% | 18.0% | 16.5% |
| English en-ls-1: quiet noise floor | 7.1% | 6.9% | 4.8% | 10.9% | 4.6% | 4.0% | 8.1% | 15.9% | 15.0% |
| English en-ls-1: babble, 10 dB | 14.6% | 12.1% | 8.6% | 26.7% | 7.5% | 8.6% | 14.6% | 38.4% | 34.0% |
| English en-ls-1: babble, 0 dB | 65.6% | 52.4% | 60.5% | 80.4% | 48.2% | 42.2% | 71.8% | 85.2% | 82.0% |
| English en-ls-1: cafeteria, 5 dB | 13.6% | 11.7% | 7.5% | 24.8% | 7.5% | 8.1% | 12.9% | 34.4% | 27.6% |
| English en-ls-1: street traffic, 5 dB | 9.6% | 7.9% | 5.8% | 16.3% | 4.8% | 5.4% | 13.4% | 22.5% | 17.3% |
| English en-ls-1: room reverb | 9.2% | 10.0% | 5.8% | 18.2% | 5.2% | 6.1% | 11.3% | 27.8% | 23.8% |
| English en-ls-1: far microphone | 45.9% | 29.9% | 23.6% | 66.6% | 23.8% | 24.6% | 43.2% | 80.0% | 77.7% |
| English en-ls-1: music bed, 8 dB | 8.6% | 9.0% | 5.6% | 20.5% | 6.9% | 5.4% | 15.4% | 28.8% | 28.8% |
| English en-ls-1: telephone band | 8.4% | 7.5% | 5.0% | 15.4% | 4.8% | 4.4% | 7.7% | 22.5% | 20.0% |
| English en-ls-1: clipping | 7.3% | 7.1% | 4.8% | 13.6% | 4.4% | 4.6% | 7.1% | 20.3% | 26.9% |
| English en-ls-1: very quiet, -35 dBFS | 6.9% | 6.7% | 4.6% | 12.9% | 4.6% | 4.2% | 7.7% | 16.9% | 14.0% |
| Italian it-fl-1: clean | 2.5% | – | – | 14.3% | 2.0% | 1.7% | 5.9% | 26.9% | – |
| Italian it-fl-1: quiet noise floor | 2.5% | – | – | 15.7% | 2.0% | 2.0% | 6.4% | 27.5% | – |
| Italian it-fl-1: babble, 10 dB | 3.6% | – | – | 41.5% | 11.8% | 6.4% | 15.4% | 56.3% | – |
| Italian it-fl-1: babble, 0 dB | 61.3% | – | – | 89.1% | 59.7% | 67.2% | 76.2% | 92.4% | – |
| Italian it-fl-1: cafeteria, 5 dB | 3.6% | – | – | 27.7% | 3.9% | 3.4% | 11.8% | 48.2% | – |
| Italian it-fl-1: room reverb | 3.1% | – | – | 20.2% | 2.5% | 3.1% | 10.1% | 37.3% | – |
| Italian it-fl-1: far microphone | 17.6% | – | – | 86.3% | 16.5% | 22.7% | 52.7% | 94.7% | – |
| Italian it-fl-1: music bed, 8 dB | 2.8% | – | – | 23.8% | 2.5% | 2.8% | 10.4% | 38.1% | – |
| Italian it-fl-1: telephone band | 2.2% | – | – | 17.9% | 2.0% | 2.0% | 8.4% | 34.2% | – |
| Italian it-fl-1: clipping | 2.2% | – | – | 15.4% | 1.1% | 2.0% | 7.6% | 32.5% | – |
| Italian it-fl-1: very quiet, -35 dBFS | 2.5% | – | – | 16.2% | 1.7% | 1.4% | 5.3% | 29.7% | – |

| model | files | audio | words | WER | dropped stretches | words in silences | repeats | speed |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Apple Speech (system) | 32 | 219 min | 29070 | 13.7% | 15 (206 s) | 24 | 1 | 102.5× |
| Distil Whisper Large v3 | 18 | 165 min | 23941 | 14.5% | 3 (23 s) | 59 | 0 | 18.6× |
| Parakeet TDT 0.6B v2 | 18 | 165 min | 23941 | 12.3% | 14 (110 s) | 17 | 0 | 348.3× |
| Whisper Base | 32 | 219 min | 29070 | 22.6% | 19 (188 s) | 13 | 1 | 81.2× |
| Whisper Large v3 | 32 | 219 min | 29070 | 13.1% | 15 (163 s) | 41 | 0 | 4.2× |
| Whisper Large v3 Turbo | 32 | 219 min | 29070 | 12.3% | 5 (42 s) | 27 | 0 | 13.8× |
| Whisper Small | 32 | 219 min | 29070 | 17.1% | 26 (291 s) | 21 | 0 | 25.8× |
| Whisper Tiny | 32 | 219 min | 29070 | 28.8% | 22 (301 s) | 50 | 1 | 141.3× |
| Whisper Tiny (English) | 18 | 165 min | 23941 | 24.2% | 18 (155 s) | 20 | 1 | 147.5× |

What went wrong beyond word errors, per file (the details are in `bench/results/full.json`):

- Apple Speech (system), `en-ami-ES2004d`: 4 dropped stretches (34 s), 8 words in silences.
- Apple Speech (system), `en-ami-IS1009c`: 1 dropped stretch (5 s), 16 words in silences, 1 inserted run (7 words), 1 repeat.
- Apple Speech (system), `en-ls-1.babble0`: 4 dropped stretches (63 s).
- Apple Speech (system), `it-fl-1.babble0`: 6 dropped stretches (105 s).
- Distil Whisper Large v3, `en-ami-ES2004d`: 3 dropped stretches (23 s), 3 words in silences.
- Distil Whisper Large v3, `en-ami-IS1009c`: 26 words in silences, 2 inserted runs (22 words).
- Distil Whisper Large v3, `en-long-50m`: 30 words in silences, 1 inserted run (10 words).
- Distil Whisper Large v3, `en-ls-1.babble0`: 2 inserted runs (13 words).
- Parakeet TDT 0.6B v2, `en-ami-ES2004d`: 6 dropped stretches (47 s), 2 words in silences.
- Parakeet TDT 0.6B v2, `en-ami-IS1009c`: 5 dropped stretches (35 s), 15 words in silences, 1 inserted run (10 words).
- Parakeet TDT 0.6B v2, `en-ls-1.babble0`: 3 dropped stretches (29 s).
- Whisper Base, `en-ami-ES2004d`: 5 dropped stretches (42 s), 3 words in silences.
- Whisper Base, `en-ami-IS1009c`: 10 words in silences, 1 inserted run (8 words).
- Whisper Base, `en-long-50m`: 1 dropped stretch (6 s).
- Whisper Base, `en-ls-1.babble0`: 1 dropped stretch (6 s), 1 repeat.
- Whisper Base, `en-ls-1.farfield`: 1 dropped stretch (8 s), 1 inserted run (6 words).
- Whisper Base, `en-ls-1.music`: 1 dropped stretch (16 s).
- Whisper Base, `it-fl-1.babble0`: 10 dropped stretches (109 s).
- Whisper Base, `it-fl-1.babble10`: 3 inserted runs (29 words).
- Whisper Base, `it-fl-1.farfield`: 1 inserted run (6 words).
- Whisper Large v3, `cs-it-en`: 3 dropped stretches (24 s).
- Whisper Large v3, `en-ami-ES2004d`: 10 dropped stretches (92 s), 15 words in silences, 3 inserted runs (26 words).
- Whisper Large v3, `en-ami-IS1009c`: 26 words in silences, 1 inserted run (17 words).
- Whisper Large v3, `it-fl-1.babble0`: 2 dropped stretches (48 s), 2 inserted runs (18 words).
- Whisper Large v3, `it-fl-1.babble10`: 3 inserted runs (26 words).
- Whisper Large v3 Turbo, `en-ami-ES2004d`: 3 dropped stretches (18 s), 4 words in silences, 1 inserted run (6 words).
- Whisper Large v3 Turbo, `en-ami-IS1009c`: 23 words in silences, 1 inserted run (24 words).
- Whisper Large v3 Turbo, `en-ls-1.babble0`: 2 inserted runs (18 words).
- Whisper Large v3 Turbo, `it-fl-1.babble0`: 2 dropped stretches (25 s), 1 inserted run (16 words).
- Whisper Large v3 Turbo, `it-fl-1.babble10`: 1 inserted run (10 words).
- Whisper Small, `cs-it-en`: 1 dropped stretch (8 s).
- Whisper Small, `en-ami-ES2004d`: 14 dropped stretches (113 s), 1 word in silences.
- Whisper Small, `en-ami-IS1009c`: 1 dropped stretch (7 s), 20 words in silences, 1 inserted run (8 words).
- Whisper Small, `en-long-50m`: 2 dropped stretches (13 s).
- Whisper Small, `en-ls-1.babble0`: 3 dropped stretches (89 s).
- Whisper Small, `en-ls-1.music`: 1 dropped stretch (16 s).
- Whisper Small, `it-fl-1.babble0`: 4 dropped stretches (44 s), 1 inserted run (6 words).
- Whisper Small, `it-fl-1.cafe`: 1 inserted run (7 words).
- Whisper Tiny, `cs-it-en`: 1 dropped stretch (11 s).
- Whisper Tiny, `en-ami-ES2004d`: 6 dropped stretches (63 s).
- Whisper Tiny, `en-ami-IS1009c`: 20 words in silences, 1 inserted run (7 words), 1 repeat.
- Whisper Tiny, `en-ls-1.babble0`: 4 dropped stretches (75 s).
- Whisper Tiny, `en-ls-1.babble10`: 1 dropped stretch (7 s).
- Whisper Tiny, `en-ls-1.farfield`: 2 inserted runs (12 words).
- Whisper Tiny, `en-ls-1.music`: 2 dropped stretches (15 s).
- Whisper Tiny, `it-fl-1.babble0`: 8 dropped stretches (131 s).
- Whisper Tiny, `it-fl-1.babble10`: 1 inserted run (6 words).
- Whisper Tiny, `it-fl-1.farfield`: 1 inserted run (6 words).
- Whisper Tiny, `it-fl-1.phone`: 16 words in silences.
- Whisper Tiny, `it-fl-1.quiet`: 14 words in silences.
- Whisper Tiny (English), `en-ami-ES2004d`: 6 dropped stretches (51 s), 4 words in silences.
- Whisper Tiny (English), `en-ami-IS1009c`: 1 dropped stretch (5 s), 16 words in silences, 2 inserted runs (25 words), 1 repeat.
- Whisper Tiny (English), `en-long-50m`: 5 dropped stretches (49 s).
- Whisper Tiny (English), `en-ls-1.babble0`: 3 dropped stretches (21 s), 1 inserted run (8 words).
- Whisper Tiny (English), `en-ls-1.clipped`: 5 inserted runs (50 words).
- Whisper Tiny (English), `en-ls-1.farfield`: 2 dropped stretches (13 s), 2 inserted runs (12 words).
- Whisper Tiny (English), `en-ls-1.music`: 1 dropped stretch (16 s).

In the meetings most dropped stretches sit where two or three people talk at once: a transcript keeps one voice there, and the words of the others count as left out. The models lose largely the same stretches.

## Cohere Transcribe 2.0 Nano and Parakeet TDT Ultra

These two were added after the sets above were measured, and have a run of their own: 31 files, 184 minutes, 22,931 words. The files are the full set's recordings without `cs-it-en` and `en-ami-ES2004d`, with five minutes of the meeting once more by themselves. An earlier script made the copies with noise, so compare the models inside this table and not with the one above.

Measured on 2026-12-15 with a debug build of the `parola` CLI on Apple M5, 16 GB, macOS 27.3; Whisper Large v3 Turbo on 2026-12-10.

| | Whisper Large v3 Turbo | Cohere Transcribe 2.0 Nano | Parakeet TDT Ultra |
|---|---:|---:|---:|
| All 31 files | 9.6% | 7.4% | 7.6% |
| English, 18 files | 9.5% | 7.6% | 7.5% |
| Italian, 13 files | 9.9% | 6.9% | 8.0% |
| English, read, 4 files (LibriSpeech test-other) | 2.8% | 3.2% | 2.8% |
| Italian, read, 3 files (FLEURS) | 2.1% | 1.8% | 2.1% |
| English, 50 minutes with four long silences | 3.2% | 2.5% | 2.7% |
| English meeting, 30 minutes (AMI, headset mix) | 17.5% | 12.5% | 12.9% |
| English meeting, 5 minutes of the same | 18.8% | 14.5% | 14.1% |
| English en-ls-1: quiet noise floor | 4.0% | 4.4% | 4.2% |
| English en-ls-1: babble, 10 dB | 8.1% | 7.9% | 5.6% |
| English en-ls-1: babble, 0 dB | 53.0% | 49.3% | 42.6% |
| English en-ls-1: cafeteria | 7.3% | 9.6% | 7.3% |
| English en-ls-1: street traffic | 5.6% | 5.8% | 4.8% |
| English en-ls-1: room reverb | 5.8% | 4.6% | 4.6% |
| English en-ls-1: far microphone | 24.8% | 12.7% | 18.6% |
| English en-ls-1: music bed | 5.8% | 4.6% | 4.8% |
| English en-ls-1: telephone band | 4.2% | 4.4% | 5.0% |
| English en-ls-1: clipping | 5.0% | 5.0% | 5.0% |
| English en-ls-1: very quiet | 4.4% | 5.4% | 4.2% |
| Italian it-fl-1: quiet noise floor | 2.0% | 1.1% | 2.0% |
| Italian it-fl-1: babble, 10 dB | 3.9% | 4.5% | 6.2% |
| Italian it-fl-1: babble, 0 dB | 82.4% | 64.7% | 64.4% |
| Italian it-fl-1: cafeteria | 3.6% | 2.0% | 2.8% |
| Italian it-fl-1: room reverb | 3.1% | 0.8% | 2.2% |
| Italian it-fl-1: far microphone | 20.7% | 7.0% | 10.9% |
| Italian it-fl-1: music bed | 2.5% | 0.8% | 2.8% |
| Italian it-fl-1: telephone band | 2.0% | 1.4% | 2.2% |
| Italian it-fl-1: clipping | 2.0% | 1.4% | 2.2% |
| Italian it-fl-1: very quiet | 1.4% | 1.4% | 2.2% |

Cohere Transcribe 2.0 Nano got 7.4% of all the words wrong, Parakeet TDT Ultra 7.6% and Whisper Large v3 Turbo 9.6%. The first two are too close to call: Cohere Transcribe 2.0 Nano is ahead on the Italian files and with the microphone far away, Parakeet TDT Ultra by a hair on the English ones.

Speed was measured on 2026-12-14 with the command that comes with FluidAudio, on 30 of the files: Parakeet TDT Ultra 141×, Cohere Transcribe 2.0 Nano 50×.

Apple Speech and Whisper Large v3 were not run beside them. `bench.py run full` measures every installed model on the same files.

## What is measured

- **WER**: substitutions, deletions and insertions over the number of words in the true text, pooled over the files of a row (all their errors over all their words). Both texts are normalised the same way first: lower case, accents and punctuation removed, numbers written as digits ("twenty five" and "25" match, as do "ventitré" and "23"), British and American spellings merged, filler words (uh, um, ehm) and sound tags such as [music] dropped. Each language has its own normaliser (`bench/parolabench/normalise.py`).
- **Dropped stretches**: 6 or more words of the true text in a row missing from the transcript, over at least 5 seconds of speech.
- **Words in silences**: transcript text placed inside a pause of 3 seconds or more where nobody speaks. The babble copies are not checked for this, since other people talk in their pauses.
- **Repeats**: a word 6 times, two words 4 times, or 3 to 8 words 3 times back to back, or the same line 3 times in a row.
- **Inserted runs**: 6 or more words in a row that are not in the true text, such as a background talker written down or text made up over noise. They count in the WER and are listed under each set.
- **Speed**: the length of the audio over the wall time of `parola transcribe` for that file, one process per file, including loading the model. Each model first transcribes 8 seconds untimed, so a model that is compiled on first use is not timed doing that.
- The language is given to the model (`--language en` or `it`); the file that switches between Italian and English runs with language detection. English-only models run on the English files only.

## How to reproduce

With the Command Line Tools installed (they bring `python3`; `afconvert` is part of macOS):

```sh
cd ParolaCore && swift build -c release --product parola && cd ..
python3 bench/bench.py run quick                 # the recordings in bench/quick, every installed model
python3 bench/bench.py run quick --models openai_whisper-large-v3_turbo
python3 bench/bench.py fetch                     # the full set's corpora, about 1.4 GB, checked against pinned SHA-256
python3 bench/bench.py run full                  # builds the full set, then runs it
python3 bench/bench.py report                    # rewrites this page from bench/results/
```

Downloads and built files go to `~/Library/Caches/parola-bench` (`--cache` to change it); `--local <folder>` uses corpus files you already have when their name and SHA-256 match. The tests for the normalisers and the scorer run with `python3 -m unittest discover -s bench/tests -t bench`.

## Sources

| corpus | licence | used for |
|---|---|---|
| [LibriSpeech ASR corpus](https://www.openslr.org/12/) | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | English files and the babble |
| [FLEURS (sentences from FLoRes-101, CC BY-SA 4.0)](https://huggingface.co/datasets/google/fleurs) | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | Italian files |
| [AMI Meeting Corpus](https://groups.inf.ed.ac.uk/ami/corpus/) | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | meetings and their transcripts |
| [DEMAND noise database](https://zenodo.org/records/1227121) | [CC BY 4.0 (as listed on the Zenodo record)](https://creativecommons.org/licenses/by/4.0/) | cafeteria and street noise |
| [Maple Leaf Rag, 1916 piano roll](https://commons.wikimedia.org/wiki/File:Maple_leaf_rag_-_played_by_Scott_Joplin_1916_V2.ogg) | [Public domain](https://creativecommons.org/publicdomain/mark/1.0/) | music bed |
| [Maple Leaf Rag, 1906 band recording](https://commons.wikimedia.org/wiki/File:1906_-_Scott_Joplin%27s_Maple_Leaf_Rag_(1899)_played_by_the_United_States_Marine_Band.ogg) | [Public domain](https://creativecommons.org/publicdomain/mark/1.0/) | music bed |

The quick set's readers, sentences and licences are listed in [`bench/quick/ATTRIBUTION.md`](../bench/quick/ATTRIBUTION.md). The full set's files are built on your Mac and never redistributed.
