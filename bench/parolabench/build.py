"""Builds the test files of a set (bench/sets/<set>.json) from the corpora, the same way every time.

Each test file is a mono 16-bit WAV (16 kHz; the phone copies 8 kHz) with a .json beside it: the language, the
utterances with their start and end in the file and their true text, the silences put between them, and the
sources. Pauses and every random choice are pinned in the set file or seeded here.
"""
import json
import os
import re
import xml.etree.ElementTree as ET

from . import audio
from .sources import SOURCES, extract_tar, extract_zip

LEAD, TAIL = 0.6, 1.0
NITE = "{http://nite.sourceforge.net/}"

CONDITIONS = {
    "floor": "a pink-noise floor at -60 dBFS RMS under everything, so the pauses are no longer digital silence",
    "babble10": "6-talker babble from other LibriSpeech readers at 10 dB SNR",
    "babble0": "the same babble at 0 dB SNR",
    "cafe": "DEMAND cafeteria noise (PCAFETER, channel 1) at 5 dB SNR",
    "street": "DEMAND street traffic noise (STRAFFIC, channel 1) at 5 dB SNR",
    "reverb": "a synthetic room: RT60 0.8 s, direct-to-reverberant +2 dB, speech level kept",
    "farfield": "a far microphone: RT60 1.0 s at -4 dB direct-to-reverberant, low-passed at 3 kHz, pink noise at "
                "15 dB SNR, speech at -32 dBFS RMS",
    "music": "a music bed (Maple Leaf Rag: the 1916 piano roll, then the 1906 band recording) at 8 dB SNR",
    "phone": "the telephone band: 300-3400 Hz, 8 kHz, a G.711 mu-law round trip",
    "clipped": "hard clipping: gain so the loudest 5% of speech samples sit at full scale",
    "quiet": "very quiet: speech at -35 dBFS RMS",
}


def load_set(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


class Corpora:
    """Reads utterances and their text out of the downloaded corpora, extracting only what a set needs."""

    def __init__(self, store):
        self.store = store
        self.root = os.path.join(store.cache, "corpora")
        self._ls_text = None
        self._fleurs = None

    def needed_librispeech(self, ids):
        root = os.path.join(self.root, "librispeech")
        want = set("LibriSpeech/test-other/%s/%s/%s.flac" % (i.split("-")[0], i.split("-")[1], i) for i in ids)
        missing = [w for w in want if not os.path.exists(os.path.join(root, w))]
        if missing or not os.path.exists(os.path.join(root, "LibriSpeech/SPEAKERS.TXT")):
            extract_tar(self.store.path("librispeech"), root,
                        lambda n: n in want or n.endswith(".trans.txt") or n.endswith(".TXT"))
        return root

    def needed_fleurs(self, names):
        root = os.path.join(self.root, "fleurs-it")
        want = set("test/" + n for n in names)
        if any(not os.path.exists(os.path.join(root, w)) for w in want):
            extract_tar(self.store.path("fleurs-audio"), root, lambda n: n.lstrip("./") in want)
        return root

    def librispeech_text(self):
        if self._ls_text is None:
            self._ls_text = {}
            base = os.path.join(self.root, "librispeech", "LibriSpeech", "test-other")
            for d, _, files in os.walk(base):
                for f in files:
                    if f.endswith(".trans.txt"):
                        with open(os.path.join(d, f), encoding="utf-8") as t:
                            for line in t:
                                uid, _, text = line.strip().partition(" ")
                                self._ls_text[uid] = text.lower()
        return self._ls_text

    def fleurs_rows(self):
        if self._fleurs is None:
            self._fleurs = {}
            with open(self.store.path("fleurs-text"), encoding="utf-8") as f:
                for line in f:
                    c = line.rstrip("\n").split("\t")
                    self._fleurs["fleurs:%s:%s" % (c[0], c[1])] = {"text": c[2], "gender": c[6].lower()}
        return self._fleurs

    def prepare(self, ids):
        ls = [i[3:] for i in ids if i.startswith("ls:")]
        fl = [i.split(":")[2] for i in ids if i.startswith("fleurs:")]
        if ls:
            self.needed_librispeech(ls)
        if fl:
            self.needed_fleurs(fl)

    def utterance(self, uid):
        if uid.startswith("ls:"):
            u = uid[3:]
            spk, chap = u.split("-")[:2]
            path = os.path.join(self.root, "librispeech", "LibriSpeech", "test-other", spk, chap, u + ".flac")
            return {"id": uid, "speaker": spk, "language": "en", "text": self.librispeech_text()[u],
                    "samples": audio.decode(path)}
        if uid.startswith("fleurs:"):
            row = self.fleurs_rows()[uid]
            path = os.path.join(self.root, "fleurs-it", "test", uid.split(":")[2])
            return {"id": uid, "speaker": "fleurs-" + row["gender"], "language": "it", "text": row["text"],
                    "samples": audio.decode(path)}
        raise ValueError("unknown utterance id %s" % uid)

    def librispeech_people(self):
        """{reader id: name} and {chapter id: (book title, chapter title)} from the corpus's own metadata."""
        base = os.path.join(self.root, "librispeech", "LibriSpeech")
        readers, chapters = {}, {}
        with open(os.path.join(base, "SPEAKERS.TXT"), encoding="utf-8") as f:
            for line in f:
                if not line.startswith(";") and line.strip():
                    p = [x.strip() for x in line.split("|", 4)]
                    readers[p[0]] = p[4]
        with open(os.path.join(base, "CHAPTERS.TXT"), encoding="utf-8") as f:
            for line in f:
                if not line.startswith(";") and line.strip():
                    p = [x.strip() for x in line.split("|", 7)]
                    chapters[p[0]] = (p[7], p[6])
        return readers, chapters


def join(utterances, gaps):
    samples = audio.silence(LEAD)
    utts, silences, t = [], [], LEAD
    for k, u in enumerate(utterances):
        if k:
            gap = gaps[k - 1]
            samples.extend(audio.silence(gap))
            n = int(round(gap * audio.SR))
            silences.append({"start": round(t, 3), "end": round(t + n / float(audio.SR), 3)})
            t += n / float(audio.SR)
        d = len(u["samples"]) / float(audio.SR)
        samples.extend(u["samples"])
        utts.append({"start": round(t, 3), "end": round(t + d, 3), "text": u["text"], "id": u["id"],
                     "speaker": u["speaker"], "language": u["language"]})
        t += d
    samples.extend(audio.silence(TAIL))
    return samples, utts, silences


def corpus_of(ids):
    names = []
    if any(i.startswith("ls:") for i in ids):
        names.append("librispeech")
    if any(i.startswith("fleurs:") for i in ids):
        names.append("fleurs-audio")
    return names


def ami_truth(root, meeting):
    """Utterances (with per-word times) and silences of 3 s or more from the AMI manual annotations."""
    utts, spans = [], []
    words_dir, seg_dir = os.path.join(root, "words"), os.path.join(root, "segments")
    for name in sorted(os.listdir(words_dir)):
        if not name.startswith(meeting + "."):
            continue
        agent = name.split(".")[1]
        elems = list(ET.parse(os.path.join(words_dir, name)).getroot())
        index = {e.get(NITE + "id"): i for i, e in enumerate(elems)}
        for e in elems:
            if e.tag == "w" and e.get("punc") != "true" and e.get("starttime") and (e.text or "").strip():
                spans.append((float(e.get("starttime")), float(e.get("endtime") or e.get("starttime"))))
        for seg in ET.parse(os.path.join(seg_dir, "%s.%s.segments.xml" % (meeting, agent))).getroot():
            child = seg.find(NITE + "child")
            if child is None:
                continue
            ids = re.findall(r"id\(([^)]+)\)", child.get("href", ""))
            if not ids or ids[0] not in index:
                continue
            a, b = index[ids[0]], index.get(ids[-1], index[ids[0]])
            toks = [e for e in elems[a:b + 1] if e.tag == "w" and e.get("punc") != "true" and (e.text or "").strip()]
            if not toks:
                continue
            times = [float(e.get("starttime")) for e in toks if e.get("starttime")]
            ends = [float(e.get("endtime")) for e in toks if e.get("endtime")]
            start = float(seg.get("transcriber_start") or (min(times) if times else 0))
            end = float(seg.get("transcriber_end") or (max(ends) if ends else start))
            utts.append({"start": round(start, 3), "end": round(end, 3), "speaker": agent, "language": "en",
                         "text": " ".join(e.text.strip() for e in toks), "id": seg.get(NITE + "id"),
                         "words": [[float(e.get("starttime") or start), float(e.get("endtime") or end), e.text.strip()]
                                   for e in toks]})
    utts.sort(key=lambda u: (u["start"], u["speaker"]))
    spans.sort()
    silences, last = [], 0.0
    for s, e in spans:
        if s - last >= 3.0:
            silences.append({"start": round(last, 3), "end": round(s, 3)})
        last = max(last, e)
    return utts, silences, last


class Builder:
    def __init__(self, store, out_dir):
        self.store = store
        self.corpora = Corpora(store)
        self.out = out_dir
        os.makedirs(out_dir, exist_ok=True)

    def path(self, name, ext=".wav"):
        return os.path.join(self.out, name + ext)

    def save(self, name, samples, meta, rate=audio.SR):
        audio.write_wav(self.path(name), samples, rate)
        meta.update(name=name, duration=round(len(samples) / float(rate), 3), sample_rate=rate,
                    pcm_sha256=audio.pcm_sha256(samples))
        with open(self.path(name, ".json"), "w", encoding="utf-8") as f:
            json.dump(meta, f, ensure_ascii=False, indent=1)
        print("built %-24s %7.1f s  %3d utterances" % (name, meta["duration"], len(meta["utterances"])))
        return meta

    def load(self, name):
        with open(self.path(name, ".json"), encoding="utf-8") as f:
            meta = json.load(f)
        return audio.read_wav(self.path(name))[0], meta

    def built(self, entry):
        p = self.path(entry["name"], ".json")
        return os.path.exists(p) and os.path.exists(self.path(entry["name"]))

    def build_set(self, spec, only=None, force=False):
        entries = [e for e in spec["files"] if not only or e["name"] in only]
        ids = [i for e in entries for i in e.get("items", [])]
        bases = {b["name"]: b for b in spec["files"]}
        for e in entries:
            if e.get("base"):
                ids += bases[e["base"]].get("items", [])
            if e.get("condition", "").startswith("babble"):
                ids += [i for t in spec["babble"][e["base"]] for i in t]
        self.corpora.prepare(ids)
        for e in entries:
            if e.get("base") and not self.built(bases[e["base"]]):
                self.build_one(bases[e["base"]], spec)
            if force or not self.built(e):
                self.build_one(e, spec)
        return [e["name"] for e in entries]

    def build_one(self, entry, spec):
        if entry.get("items"):
            return self.build_joined(entry)
        if entry.get("meeting"):
            return self.build_meeting(entry)
        return self.build_condition(entry, spec)

    def build_joined(self, entry):
        utts = [self.corpora.utterance(i) for i in entry["items"]]
        samples, truth, silences = join(utts, entry["gaps"])
        corpora = corpus_of(entry["items"])
        return self.save(entry["name"], samples, {
            "language": entry["language"], "utterances": truth, "silences": silences, "sources": entry["items"],
            "corpus": " + ".join(SOURCES[c]["corpus"] for c in corpora),
            "licence": " + ".join(sorted(set(SOURCES[c]["licence"] for c in corpora)))})

    def build_meeting(self, entry):
        m = entry["meeting"]
        root = os.path.join(self.corpora.root, "ami")
        extract_zip(self.store.path("ami-annotations"), root,
                    lambda n: re.match(r"(words|segments)/%s\." % m, n) is not None)
        src = self.store.path("ami-" + m)
        samples, rate = audio.read_wav(src)
        utts, silences, last = ami_truth(root, m)
        duration = len(samples) / float(rate)
        if duration - last >= 3:
            silences.append({"start": round(last, 3), "end": round(duration, 3)})
        return self.save(entry["name"], samples, {
            "language": "en", "utterances": utts, "silences": silences, "sources": ["ami:%s Mix-Headset" % m],
            "corpus": SOURCES["ami-" + m]["corpus"], "licence": SOURCES["ami-" + m]["licence"],
            "speakers": sorted(set(u["speaker"] for u in utts))}, rate)

    def noise_wav(self, key, member):
        root = os.path.join(self.corpora.root, "demand")
        extract_zip(self.store.path(key), root, lambda n: n == member)
        return audio.decode(os.path.join(root, member))

    def babble(self, talkers, n):
        streams = []
        for ids in talkers:
            stream = []
            for uid in ids:
                a = self.corpora.utterance(uid)["samples"]
                g = 0.1 * audio.FS / max(audio.rms(a), 1.0)
                stream.extend(v * g for v in a)
            streams.append(audio.looped(stream, n))
        k = len(streams) ** 0.5
        return [sum(x) / k for x in zip(*streams)]

    def build_condition(self, entry, spec):
        base, meta = self.load(entry["base"])
        s = [float(v) for v in base]
        utts = meta["utterances"]
        cond = entry["condition"]
        rate = audio.SR
        sources = [entry["base"]]
        if cond == "floor":
            out = [a + b * audio.FS * 10 ** (-60 / 20.0) for a, b in zip(s, audio.pink_noise(len(s), 60))]
        elif cond.startswith("babble"):
            talkers = spec["babble"][entry["base"]]
            out = audio.protect(audio.mix(s, self.babble(talkers, len(s)), utts, 10 if cond == "babble10" else 0))
            sources += [i for t in talkers for i in t]
        elif cond in ("cafe", "street"):
            key, member = ("demand-cafe", "PCAFETER/ch01.wav") if cond == "cafe" else ("demand-street", "STRAFFIC/ch01.wav")
            out = audio.protect(audio.mix(s, [float(v) for v in self.noise_wav(key, member)], utts, 5))
            sources.append(key)
        elif cond == "reverb":
            wet = audio.convolve(s, audio.room_response(0.8, 2.0, 53))
            out = audio.protect(audio.level(wet, utts, audio.dbfs(audio.speech_rms(s, utts))))
        elif cond == "farfield":
            wet = audio.convolve(s, audio.room_response(1.0, -4.0, 54))
            wet = audio.biquad(audio.biquad(wet, "lowpass", 3000), "lowpass", 3000)
            wet = audio.mix(wet, audio.pink_noise(len(wet), 53), utts, 15)
            out = audio.protect(audio.level(wet, utts, -32))
        elif cond == "music":
            bed = list(audio.decode(self.store.path("music-piano"))) + list(audio.decode(self.store.path("music-band")))
            out = audio.protect(audio.mix(s, [float(v) for v in bed], utts, 8))
            sources += ["music-piano", "music-band"]
        elif cond == "phone":
            band = s
            for kind, f in (("highpass", 300), ("highpass", 300), ("lowpass", 3400), ("lowpass", 3400)):
                band = audio.biquad(band, kind, f)
            out, rate = audio.mulaw_round_trip(audio.to_int16(audio.protect(band))), 8000
        elif cond == "clipped":
            speech = sorted(abs(v) for u in utts for v in s[int(u["start"] * audio.SR):int(u["end"] * audio.SR)])
            g = audio.FS / (speech[int(0.95 * (len(speech) - 1))] or 1)
            out = [max(-audio.FS, min(audio.FS, v * g)) for v in s]
        elif cond == "quiet":
            out = audio.level(s, utts, -35)
        else:
            raise ValueError("unknown condition %s" % cond)
        return self.save(entry["name"], audio.to_int16(out), {
            "language": meta["language"], "utterances": utts, "sources": sources,
            "silences": [] if cond.startswith("babble") else meta["silences"],
            "corpus": meta["corpus"], "licence": meta["licence"], "base": entry["base"], "condition": cond,
            "how": CONDITIONS[cond]}, rate)


def write_quick(builder, spec, dest):
    """Copies a built quick set into the repository as FLAC with its truth and an attribution file."""
    os.makedirs(dest, exist_ok=True)
    readers, chapters = builder.corpora.librispeech_people()

    def row(uid, speaker):
        if uid.startswith("ls:"):
            book, title = chapters.get(uid[3:].split("-")[1], ("?", "?"))
            return "| %s | %s (LibriVox reader %s) | %s, %s |" % (uid[3:], readers.get(speaker, "?"), speaker, book, title)
        sid, fname = uid.split(":")[1:]
        return "| FLEURS it_it test, sentence %s (%s) | not named (%s) | FLoRes-101 |" % (
            sid, fname, speaker.replace("fleurs-", ""))

    lines = ["# Quick set: sources and licences", "",
             "These recordings are built by `bench/bench.py build quick --update` from two public corpora. In each "
             "file the utterances listed are joined with pauses, one of them 10 seconds long. The `.babble10` copies "
             "add six-talker babble at 10 dB SNR, made from the other LibriSpeech utterances listed with them. "
             "Nothing else is changed. Each `.json` beside a recording holds its true text and where each utterance "
             "sits.", "",
             "- **LibriSpeech ASR corpus**, test-other, by Vassil Panayotov, Guoguo Chen, Daniel Povey and Sanjeev "
             "Khudanpur ([openslr.org/12](https://www.openslr.org/12/)), licensed "
             "[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The corpus is built from LibriVox "
             "recordings of public-domain books; the readers are named below.",
             "- **FLEURS**, Italian test split, by Alexis Conneau et al. (Google) "
             "([huggingface.co/datasets/google/fleurs](https://huggingface.co/datasets/google/fleurs)), licensed "
             "[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Its sentences come from FLoRes-101 "
             "([github.com/facebookresearch/flores](https://github.com/facebookresearch/flores)), licensed "
             "[CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). The readers are not named in the "
             "corpus.", ""]
    for entry in spec["files"]:
        name = entry["name"]
        samples, meta = builder.load(name)
        audio.encode_flac(samples, os.path.join(dest, name + ".flac"))
        meta.pop("name", None)
        meta["audio"] = name + ".flac"
        with open(os.path.join(dest, name + ".json"), "w", encoding="utf-8") as f:
            json.dump(meta, f, ensure_ascii=False, indent=1)
            f.write("\n")
        lines += ["## %s.flac" % name, ""]
        if entry.get("base"):
            lines += ["`%s.flac` with %s. The babble is made from:" % (entry["base"], meta["how"]), ""]
            ids = [i for t in spec["babble"][entry["base"]] for i in t]
            spk = {i: i[3:].split("-")[0] for i in ids}
        else:
            ids = [u["id"] for u in meta["utterances"]]
            spk = {u["id"]: u["speaker"] for u in meta["utterances"]}
        lines += ["| utterance | reader | from |", "|---|---|---|"] + [row(i, spk[i]) for i in ids] + [""]
    with open(os.path.join(dest, "ATTRIBUTION.md"), "w", encoding="utf-8") as f:
        f.write("\n".join(lines))
    print("wrote %s" % dest)
