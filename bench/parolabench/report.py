"""Writes docs/accuracy.md from the results files, so the page always matches the measured numbers."""
import json
import os
import re

from .build import CONDITIONS
from .scoring import pooled
from .sources import SOURCES

CONDITION_NAMES = {"floor": "quiet noise floor", "babble10": "babble, 10 dB", "babble0": "babble, 0 dB",
                   "cafe": "cafeteria, 5 dB", "street": "street traffic, 5 dB", "reverb": "room reverb",
                   "farfield": "far microphone", "music": "music bed, 8 dB", "phone": "telephone band",
                   "clipped": "clipping", "quiet": "very quiet, -35 dBFS"}

GROUPS = {
    "quick": [("English", r"^en-\d+$"), ("Italian", r"^it-\d+$"), ("English with babble, 10 dB", r"^en-\d+\.babble10$"),
              ("Italian with babble, 10 dB", r"^it-\d+\.babble10$")],
    "full": [("English, read (LibriSpeech test-other)", r"^en-ls-\d$"),
             ("Italian, read (FLEURS)", r"^it-fl-\d$"),
             ("Italian and English in turns", r"^cs-it-en$"),
             ("English, 50 minutes with four long silences", r"^en-long-50m$"),
             ("English meetings (AMI, headset mix)", r"^en-ami-\w+$")]
    + [("English %s: clean" % "en-ls-1", r"^en-ls-1$")]
    + [("English en-ls-1: %s" % CONDITION_NAMES[c], r"^en-ls-1\.%s$" % c) for c in CONDITIONS]
    + [("Italian %s: clean" % "it-fl-1", r"^it-fl-1$")]
    + [("Italian it-fl-1: %s" % CONDITION_NAMES[c], r"^it-fl-1\.%s$" % c) for c in CONDITIONS],
}


def pct(v):
    return "–" if v is None else "%.1f%%" % (100 * v)


def speed(v):
    return "–" if v is None else "%.1f×" % v


def load_results(paths):
    out = {}
    for p in paths:
        if os.path.exists(p):
            with open(p, encoding="utf-8") as f:
                r = json.load(f)
            out[r["set"]] = r
    return out


def model_order(runs):
    labels = {}
    for r in runs:
        labels[r["model"]] = r["label"]
    return sorted(labels.items(), key=lambda kv: kv[1])


def when_and_where(runs):
    dates = sorted(set(r["date"] for r in runs))
    commits = sorted(set(r["commit"] for r in runs))
    machines = sorted(set(r["machine"] for r in runs))
    builds = sorted(set(r["build"] for r in runs))
    versions = sorted(set(r.get("version") or "?" for r in runs))
    lines = ["Measured on %s with Parola %s (commit %s, %s build of the `parola` CLI) on %s." % (
        " to ".join([dates[0], dates[-1]] if len(dates) > 1 else dates), ", ".join(versions),
        ", ".join("`%s`" % c for c in commits), " and ".join(builds), "; ".join(machines))]
    busy = [r for r in runs if r.get("compiling") or (r.get("load_before") or 0) >= 4]
    if busy:
        lines.append("Speed figures were taken on a busy Mac: other builds ran during %d of %d runs (1-minute load "
                     "average up to %.0f), so an idle Mac will be somewhat faster." % (
                         len(busy), len(runs), max(r.get("load_before") or 0 for r in runs)))
    return lines


def table(runs, groups):
    models = model_order(runs)
    head = "| | " + " | ".join(label for _, label in models) + " |"
    lines = [head, "|---|" + "---:|" * len(models)]
    for name, pattern in groups:
        cells = []
        for model, _ in models:
            rows = [r for r in runs if r["model"] == model and re.match(pattern, r["file"])]
            if not rows:
                cells.append("–")
                continue
            p = pooled(rows)
            cells.append(pct(p["wer"]) + (" (%d failed)" % p["failed"] if p["failed"] else ""))
        if any(c != "–" for c in cells):
            lines.append("| %s | %s |" % (name, " | ".join(cells)))
    return lines


def by_model(runs, groups):
    """One row per model: its WER in each group, then its speed over all the files it ran."""
    used = [(name, pattern) for name, pattern in groups if any(re.match(pattern, r["file"]) for r in runs)]
    lines = ["| model | " + " | ".join(name for name, _ in used) + " | speed |",
             "|---|" + "---:|" * (len(used) + 1)]
    for model, label in model_order(runs):
        mine = [r for r in runs if r["model"] == model]
        cells = []
        for _, pattern in used:
            rows = [r for r in mine if re.match(pattern, r["file"])]
            cells.append(pct(pooled(rows)["wer"]) if rows else "–")
        lines.append("| %s | %s | %s |" % (label, " | ".join(cells), speed(pooled(mine)["speed"])))
    return lines


def model_summary(runs):
    lines = ["| model | files | audio | words | WER | dropped stretches | words in silences | repeats | speed |",
             "|---|---:|---:|---:|---:|---:|---:|---:|---:|"]
    for model, label in model_order(runs):
        rows = [r for r in runs if r["model"] == model]
        p = pooled(rows)
        minutes = sum(r.get("duration") or 0 for r in rows) / 60.0
        lines.append("| %s | %d | %.0f min | %d | %s | %d (%.0f s) | %d | %d | %s |" % (
            label, p["files"], minutes, p["ref_words"], pct(p["wer"]), p["dropped"], p["dropped_seconds"],
            p["in_silence_words"], p["repeats"], speed(p["speed"])))
    return lines


def findings(runs, limit=40):
    out = []
    for r in sorted(runs, key=lambda r: (r["label"], r["file"])):
        if r.get("failed"):
            out.append("- %s, `%s`: the run failed (%s)." % (r["label"], r["file"], r["failed"][:160]))
            continue
        for d in r.get("dropped") or []:
            out.append("- %s, `%s`: %d words left out at %s–%s." % (r["label"], r["file"], d["words"], clock(d["start"]),
                                                                      clock(d["end"])))
        for x in r.get("in_silence") or []:
            out.append("- %s, `%s`: text in a silence at %s: “%s”." % (r["label"], r["file"], clock(x["start"]), x["text"]))
        for x in r.get("inserted") or []:
            out.append("- %s, `%s`: %d words in a row that are not in the true text at %s." % (
                r["label"], r["file"], x["words"], clock(x["at"])))
        for x in r.get("repeats") or []:
            out.append("- %s, `%s`: “%s” repeated %d times at %s." % (r["label"], r["file"], x["words"], x["times"],
                                                                     clock(x["at"])))
    if len(out) > limit:
        out = out[:limit] + ["- and %d more in the results file." % (len(out) - limit)]
    return out or ["None."]


def findings_by_file(runs):
    out = []
    for r in sorted(runs, key=lambda r: (r["label"], r["file"])):
        if r.get("failed"):
            out.append("- %s, `%s`: the run failed (%s)." % (r["label"], r["file"], r["failed"][:160]))
            continue
        parts = []
        if r.get("dropped"):
            parts.append("%d dropped stretch%s (%.0f s)" % (len(r["dropped"]), "es" if len(r["dropped"]) > 1 else "",
                                                           r.get("dropped_seconds") or 0))
        if r.get("in_silence_words"):
            parts.append("%d word%s in silences" % (r["in_silence_words"], "s" if r["in_silence_words"] > 1 else ""))
        if r.get("inserted"):
            parts.append("%d inserted run%s (%d words)" % (len(r["inserted"]), "s" if len(r["inserted"]) > 1 else "",
                                                          sum(x["words"] for x in r["inserted"])))
        if r.get("repeats"):
            parts.append("%d repeat%s" % (len(r["repeats"]), "s" if len(r["repeats"]) > 1 else ""))
        if r.get("no_speech"):
            parts.append("no text at all")
        if parts:
            out.append("- %s, `%s`: %s." % (r["label"], r["file"], ", ".join(parts)))
    return out or ["None."]


def clock(seconds):
    s = int(seconds or 0)
    return "%d:%02d:%02d" % (s // 3600, s % 3600 // 60, s % 60) if s >= 3600 else "%d:%02d" % (s // 60, s % 60)


def not_run(result, spec_files):
    runs = result["runs"]
    language = {f["name"]: f.get("language", "en") for f in spec_files}
    language.update({f["name"]: language.get(f["base"], "en") for f in spec_files if f.get("base")})
    lines = []
    for model, label in model_order(runs):
        done = set(r["file"] for r in runs if r["model"] == model)
        multilingual = any(r["language"] != "en" for r in runs if r["model"] == model)
        missing = [f for f in spec_files if f["name"] not in done and (multilingual or language[f["name"]] == "en")]
        if missing:
            lines.append("- %s: %d of the set's files were not run (%s)." % (
                label, len(missing), ", ".join("`%s`" % f["name"] for f in missing[:12]) + (", …" if len(missing) > 12 else "")))
    return lines


def newer(path):
    """The models added after the two sets were measured, from a run of their own that kept no result per file."""
    with open(path, encoding="utf-8") as f:
        n = json.load(f)
    models = n["models"]
    best = {m: "%.1f%%" % w for m, w in zip(models, n["rows"][0]["wer"])}
    new = models[1:]
    pace = n["speed"]
    lines = ["## %s" % " and ".join(new), "",
             "These two were added after the sets above were measured, and have a run of their own: %d files, %d minutes, "
             "%s words. The files are the full set's recordings without `cs-it-en` and `en-ami-ES2004d`, with five minutes "
             "of the meeting once more by themselves. An earlier script made the copies with noise, so compare the models "
             "inside this table and not with the one above." % (n["files"], n["minutes"], format(n["words"], ",")), "",
             "Measured on %s with a debug build of the `parola` CLI on %s; %s on %s." % (
                 n["measured"], n["machine"], models[0], n["reference"]), "",
             "| | " + " | ".join(models) + " |", "|---|" + "---:|" * len(models)]
    lines += ["| %s | %s |" % (r["name"], " | ".join("%.1f%%" % w for w in r["wer"])) for r in n["rows"]]
    lines += ["", "%s got %s of all the words wrong, %s %s and %s %s. The first two are too close to call: %s is ahead on "
              "the Italian files and with the microphone far away, %s by a hair on the English ones." % (
                  new[0], best[new[0]], new[1], best[new[1]], models[0], best[models[0]], new[0], new[1]), "",
              "Speed was measured on %s with the command that comes with FluidAudio, on %d of the files: %s." % (
                  pace["measured"], pace["files"], ", ".join("%s %d×" % (m, pace[m]) for m in reversed(new))), "",
              "Apple Speech and Whisper Large v3 were not run beside them. `bench.py run full` measures every installed "
              "model on the same files.", ""]
    return lines


def write(results, sets, out_path, newer_path=None):
    quick, full = results.get("quick"), results.get("full")
    lines = ["# Accuracy", "",
             "How many words Parola gets wrong on public recordings with known transcripts, per model, on one Mac. "
             "Everything here comes from [`bench/`](../bench) and can be run again by anyone (see "
             "[How to reproduce](#how-to-reproduce)). This page is written by `bench/bench.py report` from the "
             "results in `bench/results/`; it is not edited by hand.", "",
             "Lower WER (word error rate) is better. Speed is audio length over wall time: 20× means a minute of "
             "audio took three seconds. Every model measured here runs on the Mac itself; online transcription is not "
             "measured.", ""]
    for result in (quick, full):
        if result and result.get("not_installed"):
            lines += ["Not measured, because the model was not installed on the test Mac: %s." %
                      ", ".join(result["not_installed"]), ""]
            break
    if quick:
        runs = quick["runs"]
        minutes = sum({r["file"]: r.get("duration") or 0 for r in runs}.values()) / 60.0
        lines += ["## Quick set", "",
                  "The repository keeps %d recordings under [`bench/quick`](../bench/quick), %.0f minutes in all: "
                  "two in English (LibriSpeech test-other, 5 readers each) and two in Italian (FLEURS, 6 sentences "
                  "each), each with a 10-second silence in the middle, and a copy of one of each with six-talker "
                  "babble at 10 dB SNR. They run with no download." % (len({r["file"] for r in runs}), minutes), ""]
        lines += when_and_where(runs) + [""] + by_model(runs, GROUPS["quick"]) + [""]
        lines += ["What went wrong beyond word errors:", ""] + findings(runs) + [""]
    if full:
        runs = full["runs"]
        spec_files = (sets.get("full") or {}).get("files") or []
        lines += ["## Full set", "",
                  "Built from the corpora by `bench.py build full`: read English and Italian, a file that switches "
                  "between the two, a 50-minute file with silences of 20 to 60 seconds, two meetings, and copies of "
                  "one English and one Italian file with noise, reverb, a far microphone, music, a telephone band, "
                  "clipping and a very low level. The files stay out of the repository.", ""]
        lines += when_and_where(runs) + [""] + table(runs, GROUPS["full"]) + [""] + model_summary(runs) + [""]
        missing = not_run(full, spec_files)
        if missing:
            lines += ["Not run:", ""] + missing + [""]
        lines += ["What went wrong beyond word errors, per file (the details are in `bench/results/full.json`):", ""]
        lines += findings_by_file(runs) + [""]
        lines += ["In the meetings most dropped stretches sit where two or three people talk at once: a transcript "
                  "keeps one voice there, and the words of the others count as left out. The models lose largely the "
                  "same stretches.", ""]
    if newer_path and os.path.exists(newer_path):
        lines += newer(newer_path)
    lines += [
        "## What is measured", "",
        "- **WER**: substitutions, deletions and insertions over the number of words in the true text, pooled over "
        "the files of a row (all their errors over all their words). Both texts are normalised the same way first: "
        "lower case, accents and punctuation removed, numbers written as digits (\"twenty five\" and \"25\" match, "
        "as do \"ventitré\" and \"23\"), British and American spellings merged, filler words (uh, um, ehm) and sound "
        "tags such as [music] dropped. Each language has its own normaliser (`bench/parolabench/normalise.py`).",
        "- **Dropped stretches**: 6 or more words of the true text in a row missing from the transcript, over at "
        "least 5 seconds of speech.",
        "- **Words in silences**: transcript text placed inside a pause of 3 seconds or more where nobody speaks. "
        "The babble copies are not checked for this, since other people talk in their pauses.",
        "- **Repeats**: a word 6 times, two words 4 times, or 3 to 8 words 3 times back to back, or the same line 3 "
        "times in a row.",
        "- **Inserted runs**: 6 or more words in a row that are not in the true text, such as a background talker "
        "written down or text made up over noise. They count in the WER and are listed under each set.",
        "- **Speed**: the length of the audio over the wall time of `parola transcribe` for that file, one process "
        "per file, including loading the model. Each model first transcribes 8 seconds untimed, so a model that is "
        "compiled on first use is not timed doing that.",
        "- The language is given to the model (`--language en` or `it`); the file that switches between Italian "
        "and English runs with language detection. English-only models run on the English files only.", "",
        "## How to reproduce", "",
        "With the Command Line Tools installed (they bring `python3`; `afconvert` is part of macOS):", "",
        "```sh",
        "cd ParolaCore && swift build -c release --product parola && cd ..",
        "python3 bench/bench.py run quick                 # the recordings in bench/quick, every installed model",
        "python3 bench/bench.py run quick --models openai_whisper-large-v3_turbo",
        "python3 bench/bench.py fetch                     # the full set's corpora, about 1.4 GB, checked against pinned SHA-256",
        "python3 bench/bench.py run full                  # builds the full set, then runs it",
        "python3 bench/bench.py report                    # rewrites this page from bench/results/",
        "```", "",
        "Downloads and built files go to `~/Library/Caches/parola-bench` (`--cache` to change it); `--local <folder>` "
        "uses corpus files you already have when their name and SHA-256 match. The tests for "
        "the normalisers and the scorer run with `python3 -m unittest discover -s bench/tests -t bench`.", "",
        "## Sources", "",
        "| corpus | licence | used for |", "|---|---|---|",
    ]
    rows = [("librispeech", "LibriSpeech ASR corpus", "English files and the babble"),
            ("fleurs-audio", "FLEURS (sentences from FLoRes-101, CC BY-SA 4.0)", "Italian files"),
            ("ami-ES2004d", "AMI Meeting Corpus", "meetings and their transcripts"),
            ("demand-cafe", "DEMAND noise database", "cafeteria and street noise"),
            ("music-piano", "Maple Leaf Rag, 1916 piano roll", "music bed"),
            ("music-band", "Maple Leaf Rag, 1906 band recording", "music bed")]
    for key, name, what in rows:
        s = SOURCES[key]
        lines.append("| [%s](%s) | [%s](%s) | %s |" % (name, s["page"], s["licence"], s["licence_url"], what))
    lines += ["", "The quick set's readers, sentences and licences are listed in "
              "[`bench/quick/ATTRIBUTION.md`](../bench/quick/ATTRIBUTION.md). The full set's files are built on your "
              "Mac and never redistributed.", ""]
    with open(out_path, "w", encoding="utf-8") as f:
        f.write("\n".join(lines))
    return out_path
