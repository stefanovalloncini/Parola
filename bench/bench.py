#!/usr/bin/env python3
"""Parola's accuracy check on public recordings with known transcripts.

    python3 bench/bench.py run quick                  # the recordings kept in bench/quick, every installed model
    python3 bench/bench.py fetch                      # download the full set's corpora (checked against SHA-256)
    python3 bench/bench.py run full --models <id,id>  # build the full set if needed, then run it
    python3 bench/bench.py report                     # rewrite docs/accuracy.md from bench/results/

Standard library only. Downloads, built files and raw transcripts go to --cache (default
~/Library/Caches/parola-bench); --local names folders that already hold some of the corpus files.
"""
import argparse
import glob
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from parolabench import build, report, run, sources

REPO = os.path.dirname(HERE)
QUICK = os.path.join(HERE, "quick")
RESULTS = os.path.join(HERE, "results")


def set_spec(name):
    return build.load_set(os.path.join(HERE, "sets", name + ".json"))


def store(args):
    return sources.Store(args.cache, args.local or ())


def names(text):
    return [x.strip() for x in (text or "").split(",") if x.strip()]


def cmd_fetch(args):
    s = store(args)
    for key in names(args.only) or sources.SOURCES:
        print("%-16s %s" % (key, s.path(key)))


def cmd_build(args):
    s = store(args)
    out = os.path.join(s.cache, "sets", args.set)
    b = build.Builder(s, out)
    spec = set_spec(args.set)
    built = b.build_set(spec, only=names(args.files) or None, force=args.force)
    if args.set == "quick":
        differ = []
        for entry in (e for e in spec["files"] if e["name"] in built):
            p = os.path.join(QUICK, entry["name"] + ".json")
            committed = None
            if os.path.exists(p):
                with open(p, encoding="utf-8") as f:
                    committed = json.load(f)["pcm_sha256"]
            if committed != b.load(entry["name"])[1]["pcm_sha256"]:
                differ.append(entry["name"])
        if args.update:
            if len(built) < len(spec["files"]):
                sys.exit("--update writes the whole quick set: build it without --files")
            build.write_quick(b, spec, QUICK)
        elif differ:
            print("differs from bench/quick (or missing there): %s" % ", ".join(differ))
        else:
            print("same audio as bench/quick")


def quick_files():
    out = []
    for p in sorted(glob.glob(os.path.join(QUICK, "*.json"))):
        with open(p, encoding="utf-8") as f:
            truth = json.load(f)
        out.append((os.path.splitext(os.path.basename(p))[0], os.path.join(QUICK, truth["audio"]), truth))
    return out


def built_files(args, name):
    s = store(args)
    out_dir = os.path.join(s.cache, "sets", name)
    b = build.Builder(s, out_dir)
    wanted = b.build_set(set_spec(name), only=names(args.files) or None)
    out = []
    for n in wanted:
        with open(b.path(n, ".json"), encoding="utf-8") as f:
            out.append((n, b.path(n), json.load(f)))
    return out


def cmd_run(args):
    files = quick_files() if args.set == "quick" else built_files(args, args.set)
    if args.files:
        files = [f for f in files if f[0] in names(args.files)]
    parola = run.find_parola(REPO, args.parola)
    catalog = run.installed_models(parola)
    models = [m for m in catalog if m.get("isInstalled")]
    if args.models:
        wanted = names(args.models)
        unknown = [w for w in wanted if w not in [m["name"] for m in models]]
        if unknown:
            sys.exit("not installed: %s (see `parola models list`)" % ", ".join(unknown))
        models = [m for m in models if m["name"] in wanted]
    results = args.results or os.path.join(RESULTS, args.set + ".json")
    run.run_set(args.set, files, models, catalog, parola, REPO, store(args).cache, results, merge=not args.fresh)
    print("results in %s" % results)


def cmd_rescore(args):
    if args.set == "quick":
        truths = {n: t for n, _, t in quick_files()}
    else:
        out_dir = os.path.join(store(args).cache, "sets", args.set)
        truths = {}
        for p in glob.glob(os.path.join(out_dir, "*.json")):
            with open(p, encoding="utf-8") as f:
                truths[os.path.splitext(os.path.basename(p))[0]] = json.load(f)
    results = args.results or os.path.join(RESULTS, args.set + ".json")
    run.rescore(results, store(args).cache, truths)
    print("rescored %s" % results)


def cmd_report(args):
    paths = sorted(glob.glob(os.path.join(RESULTS, "*.json")))
    results = report.load_results(paths)
    specs = {n: set_spec(n) for n in results}
    print("wrote %s" % report.write(results, specs, args.out, os.path.join(RESULTS, "apart", "newer-models.json")))


def main(argv=None):
    p = argparse.ArgumentParser(description="Parola's accuracy check on public recordings.")
    p.add_argument("--cache", default="~/Library/Caches/parola-bench", help="downloads, built files, raw transcripts")
    p.add_argument("--local", action="append", help="a folder that already holds corpus files (used in place)")
    sub = p.add_subparsers(dest="command", required=True)
    f = sub.add_parser("fetch", help="download the corpora and check their SHA-256")
    f.add_argument("--only", help="comma-separated source keys")
    f.set_defaults(func=cmd_fetch)
    b = sub.add_parser("build", help="build a set's test files from the corpora")
    b.add_argument("set", choices=["quick", "full"])
    b.add_argument("--files", help="comma-separated file names")
    b.add_argument("--force", action="store_true", help="build again even when built")
    b.add_argument("--update", action="store_true", help="quick only: write the built files into bench/quick")
    b.set_defaults(func=cmd_build)
    r = sub.add_parser("run", help="transcribe a set with the parola CLI and score it")
    r.add_argument("set", choices=["quick", "full"])
    r.add_argument("--models", help="comma-separated model ids (default: every installed model)")
    r.add_argument("--files", help="comma-separated file names")
    r.add_argument("--parola", help="path to the parola CLI (default: ParolaCore/.build/release/parola)")
    r.add_argument("--results", help="results file (default: bench/results/<set>.json)")
    r.add_argument("--fresh", action="store_true", help="start a new results file instead of updating it")
    r.set_defaults(func=cmd_run)
    c = sub.add_parser("rescore", help="score the kept transcripts again with the current scorer")
    c.add_argument("set", choices=["quick", "full"])
    c.add_argument("--results", help="results file (default: bench/results/<set>.json)")
    c.set_defaults(func=cmd_rescore)
    o = sub.add_parser("report", help="write docs/accuracy.md from bench/results")
    o.add_argument("--out", default=os.path.join(REPO, "docs", "accuracy.md"))
    o.set_defaults(func=cmd_report)
    args = p.parse_args(argv)
    args.func(args)


if __name__ == "__main__":
    main()
