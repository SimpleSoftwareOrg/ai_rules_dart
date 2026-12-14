#!/usr/bin/env python3
"""Guards the CI jobs that are split over several runners: nothing may fall between two parts.

WORKFLOWS below says, per workflow file, what to check; a workflow that splits a job adds its entry there.
  needs    the `conclusion` job waits for every job, except the ones named with a reason.
  targets  jobs that split `bazel test //...` by target patterns (the matrix key `targets`):
             - exactly one part tests `//...`, so a package or a test nobody named is still tested;
             - every pattern a part leaves out (`-//x/...`) is a pattern that another part tests, written the same;
             - following those references never comes back to a part, so a target that is left out somewhere
               ends in a part that keeps it.
  folders  jobs whose matrix lists workspaces (`folders`):
             - every workspace of the module (a directory with a MODULE.bazel) is in the matrix, or is named as
               absent with a reason, so one that is dropped or never added is an error on each platform;
             - a workspace that is in no matrix at all is named with the job whose steps run it (`elsewhere`);
             - a folder is in one shard, or every shard that has it names commands of its spec (`commands`);
               together these name every command of the e2e.yaml, each once, and no other.
  specs    a command that reads its targets from a file (`--target_pattern_file`) leaves out only what another
           command of the spec tests, or, for a target that is no test, builds.
Offline; needs PyYAML (the matrices use YAML anchors).
"""
import pathlib
import re
import shlex
import sys

import yaml

ROOT = pathlib.Path(__file__).resolve().parents[2]
# The only name of such a file: the pre-commit hook of this test runs when one changes.
PATTERN_FILE = "test_targets.txt"

DISPATCH = "runs on a dispatch that asks for it, never gates"
NEXT_BAZEL = "a forecast for the next Bazel: nightly and dispatch, never gates"
WORKFLOWS = {
    "dart-ci.yaml": {
        "module": "rules_dart",
        "not_needed": {"prebuilt-tools": DISPATCH, "apple-hooks": DISPATCH, "strict": NEXT_BAZEL, "last_rc": NEXT_BAZEL},
        # job -> the matrix key that numbers its parts
        "targets": {"test": "shard", "test-windows": "shard", "flake-sweep": "part"},
        # job -> (the `os` of its entries, {absent workspace: reason})
        "folders": {
            "test": ("ubuntu-latest", {}),
            "test-windows": (
                "windows-latest",
                dict.fromkeys(
                    ["build_hooks", "build_runner", "closed_outlines", "kernel_dep_shape", "pub_sources", "pub_workspace"],
                    "Linux only, as before the jobs were split",
                ),
            ),
            "e2e-floor": (None, dict.fromkeys([".", "dev", "tools"], "has no e2e.yaml, the floor runs specs only")),
        },
        # In no matrix: workspace -> the job with steps for it. Most are refusals that a step expects.
        "elsewhere": {
            "e2e/analysis_failure": "quick-c",
            "e2e/coverage": "quick-d",
            "e2e/digest_mismatch": "quick-a",
            "e2e/hermetic_canary": "quick-d",
            "e2e/layering_check": "quick-a",
            "e2e/pub_fetch_powershell": "test-windows",
            "e2e/pub_git_unpinned_ref": "quick-a",
            "e2e/pub_lock_conflict": "quick-a",
            "e2e/pub_lock_unpinned": "quick-a",
            "e2e/pub_package_unpinned": "quick-a",
            "e2e/pub_scanner_intruder": "quick-a",
            "e2e/pub_scc_unpinned_member": "quick-a",
            "e2e/pub_spoke_blank_sha": "quick-a",
            "e2e/pub_spoke_malformed_sha": "quick-a",
            "e2e/pub_symlink": "quick-a",
            "e2e/repro_canary": "quick-e",
            "e2e/run_home": "quick-d",
            "e2e/sdk_unknown_version": "quick-a",
        },
        # Workspaces that another one uses: they are no test of their own.
        "parts_of_others": [
            "e2e/analyze_composition/dep_module",
            "e2e/closed_outlines/ext",
            "e2e/pub_lock_cross_module/module_b",
            "e2e/pub_lock_cross_module/module_c",
            "e2e/pub_lock_scc/spoke_facts",
            "e2e/pub_scanner_intruder/intruder",
            "e2e/pub_symlink/cycle",
            "tools/conformance/overlays/counter",
            "tools/conformance/overlays/dart_pkg",
            "tools/conformance/overlays/flavors_defines",
            "tools/conformance/overlays/large",
        ],
    },
    "flutter-ci.yaml": {
        "not_needed": {"prebuilt-tools": DISPATCH, "apple-hooks": DISPATCH, "strict": NEXT_BAZEL, "last_rc": NEXT_BAZEL},
    },
    "flutter-full.yaml": {
        "not_needed": {
            "route": "e2e-macos needs it: without it that job does not pass",
            "e2e-android-linux-sandbox": DISPATCH,
        },
    },
}


def needs_problems(jobs, not_needed):
    """Jobs that `conclusion` neither needs nor is told not to need."""
    if "conclusion" not in jobs:
        return ["no job `conclusion`"]
    needs = jobs["conclusion"].get("needs", [])
    needs = {needs} if isinstance(needs, str) else set(needs)
    out = [f"`conclusion` does not need the job {j}" for j in jobs if j not in needs | set(not_needed) | {"conclusion"}]
    out += [f"the exception {j} is no job, or is needed" for j in not_needed if j not in jobs or j in needs]
    return out


def target_problems(parts):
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


def folder_problems(have, workspaces, absent):
    """Workspaces that the matrix of one job lacks, and folders or exceptions that are wrong."""
    out = [f"the workspace {w} is in no shard" for w in sorted(workspaces - have - set(absent))]
    out += [f"{f} is no workspace" for f in sorted(have - workspaces)]
    out += [f"the exception {w} is no workspace, or is in a shard" for w in sorted(set(absent) & have | set(absent) - workspaces)]
    return out


def elsewhere_problems(jobs, elsewhere, in_matrices, not_needed):
    """Workspaces outside the matrices whose job does not mention them in a step, or does not gate."""
    out = []
    for w, job in elsewhere.items():
        steps = jobs.get(job, {}).get("steps", [])
        text = "\n".join(str(s.get(k, "")) for s in steps for k in ("run", "working-directory", "env"))
        if job in not_needed or not re.search(re.escape(w) + r"(?![\w-])", text):
            out.append(f"no step of the job {job} names the workspace {w}, or the job does not gate")
        if w in in_matrices:
            out.append(f"elsewhere: {w} is in a matrix")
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


def covers(pattern, label):
    return pattern in ("//...", label) or pattern.endswith(":all") and pattern[:-3] == label.partition(":")[0] + ":"


def is_test(label, build_text):
    """Whether the target of a root or sub package is a test, by its name or the rule that declares it."""
    name = label.partition(":")[2]
    # From the call nearest to the name: a one-line call before it, such as a `load`, ends at the next call.
    rule = re.findall(r'^([\w.]+)\((?:(?!^\)|^[\w.]+\().)*?\bname = "%s"' % re.escape(name), build_text, flags=re.M | re.S)
    return re.search(r"tests?$", name) is not None or any("test" in r for r in rule)


def spec_problems(commands, read):
    """commands: {name: run}; read(path) is the text of a file of the workspace, or None."""
    out = []
    patterns = {}
    for name, run in commands.items():
        words = shlex.split(run)
        if words[:1] == ["bazel"] and len(words) > 1:
            patterns[name] = (words[1], [w for w in words[2:] if w.startswith("//")])
    for name, run in commands.items():
        for path in re.findall(r"--target_pattern_file[= ](\S+)", run):
            if path != PATTERN_FILE:
                out.append(f"{name}: the pattern file must be called {PATTERN_FILE}, not {path}")
            lines = (read(path) or "").split()
            if lines[:1] != ["//..."] or not all(x.startswith("-//") for x in lines[1:]):
                out.append(f"{name}: {path} is not `//...` and then exclusions")
                continue
            for label in (x[1:] for x in lines[1:]):
                verbs = {v for n, (v, ps) in patterns.items() if n != name and any(covers(p, label) for p in ps)}
                wild = label.endswith(("...", ":all")) or ":" not in label
                if "test" in verbs:
                    continue
                if "build" not in verbs:
                    out.append(f"{name}: no other command tests or builds {label}, which {path} leaves out")
                    continue
                if wild:
                    out.append(f"{name}: {path} leaves out {label}, which another command only builds: a test there would never run")
                    continue
                # Relative to the workspace, for the root package too.
                build_file = (pathlib.PurePosixPath(label[2:].partition(":")[0]) / "BUILD.bazel").as_posix()
                build_text = read(build_file)
                if build_text is None:
                    out.append(f"{name}: no {build_file} to look {label} up in, which {path} leaves out")
                elif is_test(label, build_text):
                    out.append(f"{name}: {path} leaves out the test {label}, which another command only builds")
    return out


def read_spec(folder):
    """{command name: its `run`, or its `args` as one line}"""
    spec = yaml.safe_load((folder / "e2e.yaml").read_text(encoding="utf-8"))
    return {c["name"]: c["run"] if "run" in c else shlex.join(c["args"]) for c in spec["commands"]}


def check(name, conf):
    """All problems of one workflow file."""
    jobs = yaml.safe_load((ROOT / ".github" / "workflows" / name).read_text(encoding="utf-8"))["jobs"]
    fails = needs_problems(jobs, conf["not_needed"])
    for job, key in conf.get("targets", {}).items():
        include = jobs[job]["strategy"]["matrix"]["include"]
        if len({e[key] for e in include}) != len(include):
            fails.append(f"{job}: two entries have the same {key}")
        for e in include:
            # A part is the root workspace alone, and the root workspace never runs without its part.
            if "folders" in e and (e["folders"].split() == ["."]) != ("targets" in e):
                fails.append(f"{job}: {key} {e[key]}: `targets` belongs to the folder `.` and to it alone")
        fails += [f"{job}: {p}" for p in target_problems({str(e[key]): e["targets"].split() for e in include if "targets" in e})]
    if "folders" not in conf:
        return fails
    module = ROOT / conf["module"]
    skip = re.compile(r"(^|/)(bazel-[^/]*|node_modules|\.[^/]+)(/|$)")
    found = {p.parent.relative_to(module).as_posix() for p in module.rglob("MODULE.bazel")}
    workspaces = {w for w in found if w == "." or not skip.search(w)} - set(conf["parts_of_others"])
    fails += [f"parts_of_others: {w} is no workspace" for w in conf["parts_of_others"] if w not in found]
    matrices = {}
    for job, (os_name, _) in conf["folders"].items():
        include = [e for e in jobs[job]["strategy"]["matrix"]["include"] if e.get("os") == os_name]
        if len(include) != len(jobs[job]["strategy"]["matrix"]["include"]):
            fails.append(f"{job}: an entry is not for {os_name}")
        matrices[job] = {f for e in include for f in e["folders"].split()}
        fails += [f"{job}: {p}" for p in command_problems(include, lambda f: list(read_spec(module / f)))]
    elsewhere = conf["elsewhere"]
    fails += elsewhere_problems(jobs, elsewhere, set().union(*matrices.values()), conf["not_needed"])
    for job, (_, absent) in conf["folders"].items():
        named = {w if w in (".", "dev", "tools") else f"e2e/{w}" for w in absent}
        fails += [f"{job}: {p}" for p in folder_problems(matrices[job], workspaces - set(elsewhere), named)]
    for spec in sorted(module.glob("e2e/*/e2e.yaml")):

        def read(path, base=spec.parent):
            return (base / path).read_text(encoding="utf-8") if (base / path).is_file() else None

        fails += [f"{spec.parent.relative_to(module)}/e2e.yaml: {p}" for p in spec_problems(read_spec(spec.parent), read)]
    return fails


def selftest():
    """Each check accepts a good case and refuses the bad ones."""

    def shards(*entries):
        return [{"shard": i, "folders": f, **({"commands": c} if c else {})} for i, (f, c) in enumerate(entries)]

    def names(_):
        return ["x", "y"]

    def jobs(*needs):
        return {"a": {}, "b": {}, "extra": {}, "conclusion": {"needs": list(needs)}}

    build = 'load("//x:defs.bzl", "dart_test")\n\ndart_test(\n    name = "first",\n)\n\ngo_binary(\n    name = "bin",\n)\n\n'
    build += 'dart_test(\n    name = "odd",\n)\n\nexports_files(["a"])\n\ndart_test(name = "short")\n'

    def spec(lines, other="bazel build //:all"):
        files = {PATTERN_FILE: "\n".join(lines), "BUILD.bazel": build}
        return spec_problems({"rest": f"bazel test --target_pattern_file={PATTERN_FILE}", "root": other}, files.get)

    cases = [
        ("needs", needs_problems(jobs("a", "b"), {"extra": ""}), True),
        ("a job nobody needs", needs_problems(jobs("a"), {"extra": ""}), False),
        ("a stale exception", needs_problems(jobs("a", "b", "extra"), {"extra": ""}), False),
        ("no conclusion", needs_problems({"a": {}}, {}), False),
        ("parts", target_problems({"1": ["//...", "-//a/..."], "2": ["//a/...", "-//a:t"], "3": ["//a:t"]}), True),
        ("no rest", target_problems({"1": ["//a/..."]}), False),
        ("an orphan", target_problems({"1": ["//...", "-//a/..."], "2": ["//a:t"]}), False),
        ("a loop", target_problems({"1": ["//...", "-//a/..."], "2": ["//a/...", "-//a:t"], "3": ["//a:t", "-//a/..."]}), False),
        ("a late pattern", target_problems({"1": ["-//a/...", "//..."], "2": ["//a/..."]}), False),
        ("an empty part", target_problems({"1": ["//..."], "2": []}), False),
        ("folders", folder_problems({"a", "b"}, {"a", "b", "c"}, {"c": ""}), True),
        ("a dropped folder", folder_problems({"a"}, {"a", "b", "c"}, {"c": ""}), False),
        ("an unknown folder", folder_problems({"a", "z"}, {"a"}, {}), False),
        ("a stale folder exception", folder_problems({"a", "b"}, {"a", "b"}, {"b": ""}), False),
        ("a step elsewhere", elsewhere_problems({"a": {"steps": [{"run": "cd e2e/x && bazel test //..."}]}}, {"e2e/x": "a"}, set(), {}), True),
        ("a step that is gone", elsewhere_problems({"a": {"steps": [{"run": "cd e2e/x_y"}]}}, {"e2e/x": "a"}, set(), {}), False),
        ("commands", command_problems(shards(("a", "x"), ("a", "y"), ("b c", None)), names), True),
        ("a missing command", command_problems(shards(("a", "x")), names), False),
        ("a command twice", command_problems(shards(("a", "x y"), ("a", "y")), names), False),
        ("an unknown command", command_problems(shards(("a", "x y z")), names), False),
        ("a folder twice", command_problems(shards(("a", None), ("a", None)), names), False),
        ("a whole folder and a part", command_problems(shards(("a", "x y"), ("a", None)), names), False),
        ("commands for two folders", command_problems(shards(("a b", "x y")), names), False),
        ("a binary left out and built", spec(["//...", "-//:bin"]), True),
        ("a package left out and tested", spec(["//...", "-//:all"], "bazel test //:all"), True),
        ("a package left out and only built", spec(["//...", "-//:all"]), False),
        ("a test left out and only built", spec(["//...", "-//:a_test"]), False),
        ("a test of another name left out and only built", spec(["//...", "-//:odd"]), False),
        ("a test right after a load left out and only built", spec(["//...", "-//:first"]), False),
        ("a test on one line left out and only built", spec(["//...", "-//:short"]), False),
        ("a target of a package without a BUILD file", spec(["//...", "-//gone:bin"], "bazel build //gone:all"), False),
        ("a target left out and forgotten", spec(["//...", "-//:bin"], "bazel build //b"), False),
        ("a pattern file without //...", spec(["//a/..."]), False),
        ("a pattern file of another name", spec_problems({"t": "bazel test --target_pattern_file=x.txt"}, {"x.txt": "//..."}.get), False),
    ]
    return [f"selftest: {what} is {'refused: ' + str(out) if good else 'accepted'}" for what, out, good in cases if bool(out) == good]


def main():
    fails = selftest()
    for name, conf in WORKFLOWS.items():
        fails += [f"{name}: {p}" for p in check(name, conf)]
    if fails:
        print("\n".join("FAIL " + f for f in fails))
        return 1
    print("ci_parts_test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
