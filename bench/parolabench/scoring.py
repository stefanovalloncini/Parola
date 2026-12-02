"""Scores one transcript against a test file's truth: word error rate, and the failures a single rate hides.

- WER: substitutions, deletions and insertions over the reference's words, after both sides are normalised.
- Dropped stretches: at least 6 reference words in a row left out, spanning 5 s or more of dense speech.
- Text in known silences: transcript segments that sit in a pause of 3 s or more where nobody speaks.
- Repeats: the same word 6 times, two words 4 times or 3 to 8 words 3 times back to back, or the same segment
  3 times in a row.
- Inserted runs: 6 or more words in a row that are in the transcript and not in the reference.
- Filler lines: stock lines such as "thanks for watching" that a model can write over silence or music.
- Speed: audio length over wall time (10.0 means ten times faster than real time).
"""
import difflib
from bisect import bisect_left
from collections import Counter

from .normalise import normalise

EXACT_CELLS = 4_000_000
DROPPED_MIN_WORDS = 6
DROPPED_MIN_SECONDS = 5.0
SILENCE_MIN_SECONDS = 3.0
INSERTED_MIN_WORDS = 6
FILLER_LINES = ["thank you for watching", "thanks for watching", "subtitles by", "amara.org", "sottotitoli",
                "grazie per la visione", "iscriviti al canale", "please subscribe", "♪", "transcribed by"]


def _levenshtein(ref, hyp):
    """Exact edit-distance alignment with backtrace; ops are (op, ref index or None, hyp index or None)."""
    n, m = len(ref), len(hyp)
    if n * m > 6_000_000:  # a huge unmatched gap: align it on the diagonal, an upper bound on its cost
        ops = [("S" if ref[k] != hyp[k] else "M", k, k) for k in range(min(n, m))]
        ops += [("D", k, None) for k in range(m, n)] + [("I", None, k) for k in range(n, m)]
        return ops
    prev = list(range(m + 1))
    back = [bytearray([2] * (m + 1))]
    for i in range(1, n + 1):
        cur = [i] + [0] * m
        b = bytearray(m + 1)
        b[0] = 1
        r = ref[i - 1]
        for j in range(1, m + 1):
            d = prev[j - 1] + (r != hyp[j - 1])
            u = prev[j] + 1
            left = cur[j - 1] + 1
            if d <= u and d <= left:
                cur[j], b[j] = d, 0
            elif u <= left:
                cur[j], b[j] = u, 1
            else:
                cur[j], b[j] = left, 2
        back.append(b)
        prev = cur
    ops, i, j = [], n, m
    while i or j:
        k = back[i][j] if i and j else (1 if i else 2)
        if k == 0:
            ops.append(("M" if ref[i - 1] == hyp[j - 1] else "S", i - 1, j - 1))
            i, j = i - 1, j - 1
        elif k == 1:
            ops.append(("D", i - 1, None))
            i -= 1
        else:
            ops.append(("I", None, j - 1))
            j -= 1
    return ops[::-1]


def _shifted(ops, ri, hi):
    return [(op, None if x is None else x + ri, None if y is None else y + hi) for op, x, y in ops]


def _unique_anchors(ref, hyp):
    """Words found exactly once on each side, kept in the longest run that is in order on both sides."""
    rc, hc = Counter(ref), Counter(hyp)
    rpos = {w: i for i, w in enumerate(ref) if rc[w] == 1}
    pairs = sorted((rpos[w], j) for j, w in enumerate(hyp) if hc[w] == 1 and w in rpos)
    tails, tail_index, prev = [], [], [None] * len(pairs)
    for k, (_, j) in enumerate(pairs):
        p = bisect_left(tails, j)
        if p == len(tails):
            tails.append(j)
            tail_index.append(k)
        else:
            tails[p] = j
            tail_index[p] = k
        prev[k] = tail_index[p - 1] if p else None
    out, k = [], tail_index[-1] if tail_index else None
    while k is not None:
        out.append(pairs[k])
        k = prev[k]
    return out[::-1]


def align(ref, hyp, depth=0):
    """Word alignment: an exact edit distance when the texts are short enough, otherwise words that occur once on
    each side anchor the alignment (difflib's matching blocks when there are none) and the gaps are aligned exactly."""
    if len(ref) * len(hyp) <= EXACT_CELLS or not ref or not hyp:
        return _levenshtein(ref, hyp)
    anchors = _unique_anchors(ref, hyp) if depth < 50 else []
    if anchors:
        ops, ri, hi = [], 0, 0
        for a, b in anchors:
            ops += _shifted(align(ref[ri:a], hyp[hi:b], depth + 1), ri, hi)
            ops.append(("M", a, b))
            ri, hi = a + 1, b + 1
        return ops + _shifted(align(ref[ri:], hyp[hi:], depth + 1), ri, hi)
    ops, ri, hi = [], 0, 0
    for a, b, size in difflib.SequenceMatcher(None, ref, hyp, autojunk=False).get_matching_blocks():
        ops += _shifted(_levenshtein(ref[ri:a], hyp[hi:b]), ri, hi)
        ops += [("M", a + k, b + k) for k in range(size)]
        ri, hi = a + size, b + size
    return ops


def _counts(ops):
    c = {"M": 0, "S": 0, "D": 0, "I": 0}
    for op, _, _ in ops:
        c[op] += 1
    return c


def word_errors(ref, hyp):
    c = _counts(align(ref, hyp))
    return {"ref": len(ref), "sub": c["S"], "del": c["D"], "ins": c["I"]}


def reference_tokens(truth):
    """[(word, time, utterance index)]; times come from the words when the truth has them, else are spread evenly
    over the utterance. With word times the words are put in time order, so where people talk over each other the
    reference reads the way a single transcript would."""
    lang = truth.get("language")
    toks, timed = [], False
    for k, u in enumerate(truth.get("utterances") or []):
        if u.get("words"):
            timed = True
            for a, b, w in u["words"]:
                toks += [(t, (a + b) / 2.0, k) for t in normalise(w, lang)]
        else:
            words = normalise(u["text"], lang)
            span = u["end"] - u["start"]
            toks += [(t, u["start"] + span * (i + 0.5) / len(words), k) for i, t in enumerate(words)]
    return sorted(toks, key=lambda x: x[1]) if timed else toks


def transcript_tokens(segments, language):
    toks = []
    for k, s in enumerate(segments):
        words = normalise(s.get("text", ""), language)
        start = float(s.get("start", 0))
        span = max(0.0, float(s.get("end", start)) - start)
        toks += [(t, start + span * (i + 0.5) / len(words), k) for i, t in enumerate(words)]
    return toks


def _deleted_runs(ops, allow=2):
    """Runs of deleted reference indices, merging runs split by `allow` or fewer other reference words."""
    out, cur = [], []
    for x in (x for op, x, _ in ops if op == "D"):
        if cur and x - cur[-1] > allow + 1:
            out.append(cur)
            cur = []
        cur.append(x)
    return out + [cur] if cur else out


def dropped_stretches(ops, ref):
    out = []
    for run in _deleted_runs(ops):
        t0, t1 = ref[run[0]][1], ref[run[-1]][1]
        if len(run) < DROPPED_MIN_WORDS or t1 - t0 < DROPPED_MIN_SECONDS or len(run) < t1 - t0:
            continue
        out.append({"start": round(t0, 2), "end": round(t1, 2), "words": len(run),
                    "text": " ".join(w for w, _, _ in ref[run[0]:run[-1] + 1])[:300]})
    return out


def inserted_runs(ops, hyp):
    out, cur = [], []
    for op, _, y in ops + [("M", None, None)]:
        if op == "I":
            cur.append(y)
            continue
        if len(cur) >= INSERTED_MIN_WORDS:
            out.append({"at": round(hyp[cur[0]][1], 2), "words": len(cur),
                        "text": " ".join(hyp[k][0] for k in cur)[:300]})
        cur = []
    return out


def repeats(hyp, segments, language):
    """Loops: an n-word run said again and again back to back, or the same segment three or more times in a row."""
    words = [t for t, _, _ in hyp]
    found, covered = [], set()
    for n in range(1, 9):
        need = 6 if n == 1 else 4 if n == 2 else 3
        i = 0
        while i <= len(words) - need * n:
            gram = words[i:i + n]
            reps = 1
            while words[i + reps * n:i + (reps + 1) * n] == gram:
                reps += 1
            if reps >= need and (n == 1 or len(set(gram)) > 1):
                found.append({"at": round(hyp[i][1], 2), "words": " ".join(gram), "times": reps})
                covered.update(hyp[k][2] for k in range(i, i + reps * n))
                i += reps * n
            else:
                i += 1
    texts = [" ".join(normalise(s.get("text", ""), language)) for s in segments]
    i = 0
    while i < len(texts) - 2:
        j = i + 1
        while j < len(texts) and texts[j] == texts[i]:
            j += 1
        if texts[i] and j - i >= 3 and not covered.intersection(range(i, j)):
            found.append({"at": round(float(segments[i].get("start", 0)), 2), "words": texts[i][:80], "times": j - i})
        i = j
    return found


def text_in_silences(truth, segments, language):
    silences = [(s["start"], s["end"]) for s in truth.get("silences") or [] if s["end"] - s["start"] >= SILENCE_MIN_SECONDS]
    speech = [(u["start"], u["end"]) for u in truth.get("utterances") or []]
    out = []
    for s in segments:
        a = float(s.get("start", 0))
        b = float(s.get("end", a))
        if b <= a:
            b = a + 0.5
        inside = sum(max(0.0, min(b, y) - max(a, x)) for x, y in silences)
        spoken = sum(max(0.0, min(b, y) - max(a, x)) for x, y in speech)
        words = len(normalise(s.get("text", ""), language))
        if words and inside >= 0.8 * (b - a) and spoken < 0.3:
            out.append({"start": round(a, 2), "end": round(b, 2), "text": s["text"].strip()[:120], "words": words})
    return out


def filler_lines(segments):
    return [{"at": round(float(s.get("start", 0)), 2), "text": s["text"].strip()[:80]} for s in segments
            if any(f in s["text"].lower() for f in FILLER_LINES)]


def score(truth, segments, wall=None):
    """Scores `segments` ([{start, end, text}] as the CLI's json export writes them) against `truth` (a test file's
    .json: language, duration, utterances, silences); `wall` is the run's wall time in seconds."""
    lang = truth.get("language")
    segs = sorted((s for s in segments or [] if (s.get("text") or "").strip()), key=lambda s: float(s.get("start", 0)))
    ref = reference_tokens(truth)
    hyp = transcript_tokens(segs, lang)
    ops = align([t for t, _, _ in ref], [t for t, _, _ in hyp])
    c = _counts(ops)
    duration = truth.get("duration")
    errors = c["S"] + c["D"] + c["I"]
    dropped = dropped_stretches(ops, ref)
    in_silence = text_in_silences(truth, segs, lang)
    return {
        "ref_words": len(ref), "hyp_words": len(hyp), "sub": c["S"], "del": c["D"], "ins": c["I"], "errors": errors,
        "wer": errors / float(len(ref)) if ref else None,
        "dropped": dropped, "dropped_seconds": round(sum(d["end"] - d["start"] for d in dropped), 1),
        "in_silence": in_silence, "in_silence_words": sum(x["words"] for x in in_silence),
        "repeats": repeats(hyp, segs, lang), "inserted": inserted_runs(ops, hyp), "filler_lines": filler_lines(segs),
        "no_speech": bool(ref) and not hyp,
        "duration": duration, "wall": wall,
        "speed": round(duration / wall, 2) if wall and duration else None,
    }


def pooled(rows):
    """One line for a group of scored files: WER over all their words, speed over all their audio."""
    ok = [r for r in rows if not r.get("failed")]
    words = sum(r.get("ref_words") or 0 for r in ok)
    errors = sum(r.get("errors") or 0 for r in ok)
    timed = [r for r in ok if r.get("wall") and r.get("duration")]
    wall = sum(r["wall"] for r in timed)
    return {
        "files": len(rows), "failed": len(rows) - len(ok), "ref_words": words, "errors": errors,
        "wer": errors / float(words) if words else None,
        "speed": sum(r["duration"] for r in timed) / wall if wall else None,
        "dropped": sum(len(r.get("dropped") or []) for r in ok),
        "dropped_seconds": round(sum(r.get("dropped_seconds") or 0 for r in ok), 1),
        "in_silence_words": sum(r.get("in_silence_words") or 0 for r in ok),
        "repeats": sum(len(r.get("repeats") or []) for r in ok),
    }
