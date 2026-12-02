"""Runs the parola CLI over a set's test files, one process per file and model, and scores each transcript."""
import datetime
import json
import os
import subprocess
import sys
import time

from . import audio
from .scoring import score

COMPILERS = ("swift-frontend", "swift-build", "xcodebuild", "clang")


def sh(*cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, check=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return ""


def machine():
    mem = int(sh("/usr/sbin/sysctl", "-n", "hw.memsize") or 0)
    perf = sh("/usr/sbin/sysctl", "-n", "hw.perflevel0.physicalcpu")
    eff = sh("/usr/sbin/sysctl", "-n", "hw.perflevel1.physicalcpu")
    cores = "%s performance + %s efficiency cores" % (perf, eff) if perf and eff else "%s cores" % sh("/usr/sbin/sysctl", "-n", "hw.ncpu")
    return "%s, %s, %d GB, macOS %s" % (sh("/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string") or "Mac", cores,
                                         round(mem / 2 ** 30), sh("/usr/bin/sw_vers", "-productVersion"))


def compiling():
    return any(sh("/usr/bin/pgrep", "-x", name) for name in COMPILERS)


def commit(repo):
    """The last commit that changed ParolaCore, which is what the CLI is built from."""
    head = sh("/usr/bin/git", "-C", repo, "log", "-1", "--format=%h", "--", "ParolaCore")
    dirty = sh("/usr/bin/git", "-C", repo, "status", "--porcelain", "--", "ParolaCore")
    return head + ("+changes" if dirty else "")


def find_parola(repo, given=None):
    if given:
        return os.path.abspath(given)
    built = os.path.join(repo, "ParolaCore", ".build", "release", "parola")
    if not os.path.exists(built):
        print("building the parola CLI (release)...", file=sys.stderr)
        subprocess.run(["swift", "build", "-c", "release", "--product", "parola"], cwd=os.path.join(repo, "ParolaCore"),
                       check=True)
    return built


def installed_models(parola):
    out = subprocess.run([parola, "models", "list", "--json"], capture_output=True, text=True, check=True).stdout
    return json.loads(out)


def language_for(meta):
    lang = meta.get("language") or ""
    return None if "+" in lang else lang


def transcribe(parola, path, model, language, out_json, timeout):
    cmd = [parola, "transcribe", path, "--model", model, "--format", "json", "--output", out_json]
    if language:
        cmd += ["--language", language]
    started = time.monotonic()
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return time.monotonic() - started, "timed out after %d s" % timeout
    wall = time.monotonic() - started
    if p.returncode != 0:
        return wall, "exit %d: %s" % (p.returncode, (p.stderr or "").strip()[-300:])
    return wall, None


def warm_up(parola, model, language, path, scratch):
    """One untimed run on the first seconds of a test file, so a model compiled on first use is not timed."""
    clip = os.path.join(scratch, "warm-up.wav")
    samples, rate = audio.read_wav(path) if path.endswith(".wav") else (audio.decode(path), audio.SR)
    audio.write_wav(clip, samples[:rate * 8], rate)
    transcribe(parola, clip, model, language, os.path.join(scratch, "warm-up.json"), 900)


def run_set(set_name, files, models, installed, parola, repo, cache, results_path, merge=True, log=print):
    """`files` is [(name, audio path, truth dict)]; `models` is the entries of the CLI's model list to run, out of
    `installed` (the whole list)."""
    results = {"set": set_name, "runs": []}
    if merge and os.path.exists(results_path):
        with open(results_path, encoding="utf-8") as f:
            results = json.load(f)
    where = machine()
    sha = commit(repo)
    version = sh(parola, "--version")
    build = "release" if "/release/" in parola else "debug" if "/debug/" in parola else "as given"
    results["not_installed"] = sorted(m.get("label") or m["name"] for m in installed if not m.get("isInstalled"))
    for m in models:
        scratch = os.path.join(cache, "runs", set_name, m["name"])
        os.makedirs(scratch, exist_ok=True)
        todo = [(n, p, t) for n, p, t in files if m.get("isMultilingual", True) or t.get("language") == "en"]
        if not todo:
            continue
        warm_up(parola, m["name"], language_for(todo[0][2]), todo[0][1], scratch)
        for name, path, truth in todo:
            out_json = os.path.join(scratch, name + ".json")
            if os.path.exists(out_json):
                os.remove(out_json)
            load = os.getloadavg()[0]
            busy = compiling()
            lang = language_for(truth)
            wall, failure = transcribe(parola, path, m["name"], lang, out_json, max(600, int(truth["duration"] * 4)))
            row = {"model": m["name"], "label": m.get("label") or m["name"], "file": name, "language": truth.get("language"),
                   "language_given": lang or "auto", "condition": truth.get("condition"), "corpus": truth.get("corpus"),
                   "commit": sha, "version": version, "build": build, "machine": where,
                   "date": datetime.date.today().isoformat(), "load_before": round(load, 1), "compiling": busy}
            if failure:
                row.update(failed=failure, duration=truth["duration"], wall=round(wall, 2))
                log("%-32s %-22s FAILED %s" % (m["name"], name, failure[:120]))
            else:
                with open(out_json, encoding="utf-8") as f:
                    segments = json.load(f).get("segments") or []
                s = score(truth, segments, wall=round(wall, 2))
                row.update(s)
                log("%-32s %-22s WER %5.1f%%  %5.1fx real time  load %.1f%s" % (
                    m["name"], name, 100 * (s["wer"] or 0), s["speed"] or 0, load, ", compiling" if busy else ""))
            results["runs"] = [r for r in results["runs"] if (r["model"], r["file"]) != (m["name"], name)] + [row]
            results["runs"].sort(key=lambda r: (r["model"], r["file"]))
            os.makedirs(os.path.dirname(os.path.abspath(results_path)), exist_ok=True)
            with open(results_path + ".part", "w", encoding="utf-8") as f:
                json.dump(results, f, ensure_ascii=False, indent=1)
                f.write("\n")
            os.replace(results_path + ".part", results_path)
    return results


def rescore(results_path, cache, truths, log=print):
    """Scores the kept transcripts of a results file again with the current scorer, keeping each run's timing."""
    with open(results_path, encoding="utf-8") as f:
        results = json.load(f)
    for row in results["runs"]:
        out_json = os.path.join(cache, "runs", results["set"], row["model"], row["file"] + ".json")
        if row.get("failed") or row["file"] not in truths or not os.path.exists(out_json):
            log("kept as it was: %s %s" % (row["model"], row["file"]))
            continue
        with open(out_json, encoding="utf-8") as f:
            segments = json.load(f).get("segments") or []
        row.update(score(truths[row["file"]], segments, wall=row.get("wall")))
    with open(results_path + ".part", "w", encoding="utf-8") as f:
        json.dump(results, f, ensure_ascii=False, indent=1)
        f.write("\n")
    os.replace(results_path + ".part", results_path)
    return results
