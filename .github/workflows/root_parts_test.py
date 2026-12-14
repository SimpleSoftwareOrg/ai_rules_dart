#!/usr/bin/env python3
"""Guards the parts of the rules_dart root workspace in dart-ci.yaml.

The jobs `test` (Linux), `test-windows` and `flake-sweep` each split `bazel test //...` over several
runners by target patterns (the matrix key `targets`). Nothing may fall between two parts. For each job:
  1. exactly one part tests `//...`, so a package or a test nobody named is still tested;
  2. every pattern a part leaves out (`-//x/...`) is a pattern that another part tests, written the same;
  3. following those references never comes back to a part, so a target that is left out somewhere
     ends in a part that keeps it.
The same for a folder whose spec (e2e.yaml) is split over several shards by command names (the matrix key
`commands`), in `test` (Linux), `test-windows` and `e2e-floor`:
  4. a folder is in one shard, or every shard that has it names commands;
  5. those shards together name every command of the spec, each once, and no other.
Offline; needs PyYAML (the matrix uses YAML anchors).
"""
import pathlib
import sys

import yaml

WORKFLOW = pathlib.Path(__file__).resolve().parent / "dart-ci.yaml"
MODULE = WORKFLOW.parents[2] / "rules_dart"


def problems(parts):
    """What is wrong with the parts ({name: list of patterns}) of one job."""
    out = []
    keeps = {n: {p for p in ps if not p.startswith("-")} for n, ps in parts.items()}
    drops = {n: {p[1:] for p in ps if p.startswith("-")} for n, ps in parts.items()}
    whole = [n for n in parts if "//..." in keeps[n]]
    if len(whole) != 1:
        out.append(f"{len(whole)} parts test //..., expected 1")
    edges = {n: set() for n in parts}
    for n, ps in parts.items():
        if not keeps[n]:
            out.append(f"part {n} tests nothing")
        # Bazel applies the patterns in order: an exclusion before the pattern it cuts does nothing.
        signs = [p.startswith("-") for p in ps]
        if signs != sorted(signs):
            out.append(f"part {n}: a pattern follows an exclusion")
        for p in sorted(drops[n]):
            owners = {m for m in parts if m != n and p in keeps[m]}
            if not owners:
                out.append(f"part {n} leaves out {p}, which no other part tests")
            edges[n] |= owners
    done = set()
    while True:
        ready = [n for n in parts if n not in done and edges[n] <= done]
        if not ready:
            break
        done.update(ready)
    if len(done) != len(parts):
        out.append(f"the parts {sorted(set(parts) - done)} leave targets to each other")
    return out


def command_problems(include, spec_names):
    """What is wrong with the folders and `commands` of one job; spec_names(folder) lists its spec's commands."""
    out = []
    shards = {}
    for e in include:
        for folder in e["folders"].split():
            if folder != ".":
                shards.setdefault(folder, []).append(e)
        if "commands" in e and len(e["folders"].split()) != 1:
            out.append(f"shard {e['shard']}: `commands` needs exactly one folder")
    for folder, es in shards.items():
        split = ["commands" in e for e in es]
        if len(es) > 1 and not all(split):
            out.append(f"{folder} is in {len(es)} shards and one of them runs all of it")
        if any(split):
            got = sorted(c for e in es for c in e.get("commands", "").split())
            if got != sorted(spec_names(folder)):
                out.append(f"{folder}: the shards run {got}, the spec has {sorted(spec_names(folder))}")
    return out


def spec_names(folder):
    spec = yaml.safe_load((MODULE / folder / "e2e.yaml").read_text(encoding="utf-8"))
    return [c["name"] for c in spec["commands"]]


def selftest():
    good = {"1": ["//...", "-//a/..."], "2": ["//a/...", "-//a:t"], "3": ["//a:t"]}
    bad = {
        "no rest": {"1": ["//a/..."]},
        "an orphan": {"1": ["//...", "-//a/..."], "2": ["//a:t"]},
        "a loop": {"1": ["//...", "-//a/..."], "2": ["//a/...", "-//a:t"], "3": ["//a:t", "-//a/..."]},
        "a late pattern": {"1": ["-//a/...", "//..."], "2": ["//a/..."]},
        "an empty part": {"1": ["//..."], "2": []},
    }
    fails = [f"selftest: the well-formed parts are refused: {problems(good)}"] if problems(good) else []
    fails += [f"selftest: {name} is accepted" for name, parts in bad.items() if not problems(parts)]

    def shards(*entries):
        return [{"shard": i, "folders": f, **({"commands": c} if c else {})} for i, (f, c) in enumerate(entries)]

    def names(_):
        return ["x", "y"]

    good = shards(("a", "x"), ("a", "y"), ("b c", None))
    if command_problems(good, names):
        fails.append(f"selftest: the well-formed commands are refused: {command_problems(good, names)}")
    for name, bad in {
        "a missing command": shards(("a", "x")),
        "a command twice": shards(("a", "x y"), ("a", "y")),
        "an unknown command": shards(("a", "x y z")),
        "a folder twice": shards(("a", None), ("a", None)),
        "a whole folder and a part": shards(("a", "x y"), ("a", None)),
        "commands for two folders": shards(("a b", "x y")),
    }.items():
        if not command_problems(bad, names):
            fails.append(f"selftest: {name} is accepted")
    return fails


def main():
    fails = selftest()
    jobs = yaml.safe_load(WORKFLOW.read_text(encoding="utf-8"))["jobs"]
    for job, key in (("test", "shard"), ("test-windows", "shard"), ("flake-sweep", "part")):
        include = jobs[job]["strategy"]["matrix"]["include"]
        parts = {str(e[key]): e["targets"].split() for e in include if "targets" in e}
        if len({e[key] for e in include}) != len(include):
            fails.append(f"{job}: two entries have the same {key}")
        for e in include:
            # A part is the root workspace alone, and the root workspace never runs without its part.
            if job != "flake-sweep" and (e["folders"].split() == ["."]) != ("targets" in e):
                fails.append(f"{job}: shard {e[key]}: `targets` belongs to the folder `.` and to it alone")
        fails += [f"{job}: {p}" for p in problems(parts)]
    for job, os_name in (("test", "ubuntu-latest"), ("test-windows", "windows-latest"), ("e2e-floor", None)):
        include = [e for e in jobs[job]["strategy"]["matrix"]["include"] if e.get("os") == os_name]
        if not include:
            fails.append(f"{job}: no entries for {os_name}")
        fails += [f"{job}: {p}" for p in command_problems(include, spec_names)]
    if fails:
        print("\n".join("FAIL " + f for f in fails))
        return 1
    print("root_parts_test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
