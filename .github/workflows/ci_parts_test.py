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
               (A job whose matrix is not meant to have them all has None for the exceptions, and may
               have entries without `folders`, whose workspaces its steps name.)
             - a workspace that is in no matrix at all is named with the job whose steps run it, or with the
               other workflow file that names it (`elsewhere`);
             - a folder is in one shard, or every shard that has it names commands of its spec (`commands`);
               together these name every command of the e2e.yaml, each once, and no other.
  legs     a step or job with `if: matrix.x == 'y'` (x: leg, part or shard)
           names a value that the matrix has: another one never runs.
  specs    a command that reads its targets from a file (`--target_pattern_file`) leaves out only what another
           command of the spec tests, or, for a target that is no test, builds. Or the file is a list that a
           `bazel query` of the spec writes: then one list has the targets whose label matches, another is `//...`
           without the same match, and the spec tests both. (A test without its list fails by itself.)
           The same holds for the steps of a job whose `TARGETS` is such a query.
  unrun    every command of every e2e*.yaml runs on each system that its `os` names, or on one when it names none:
           a job that gates or runs nightly calls the e2e runner for it, or has a step in that folder that holds all
           targets and flags of the command. A job or a leg that starts only on request does not count. The rest stands
           in `unrun` with a reason, and leaves it once it runs. What this script cannot read counts as not run: the
           runner behind another script, or a loop over a shell variable. It does not see whether a step can fail
           (`continue-on-error`, `|| true`), nor whether it expects what the e2e.yaml expects.
  shapes   every e2e*.yaml of a module's examples has the keys that the parser of its e2e runner takes, and `replace_in_files`
           in that runner's form: a runner refuses the whole file otherwise, on main. The keys are read from the parser's source.
           It is not the parser: a value of a wrong type still gets through.
  fetches  a Linux job that uses Bazel calls ci_fetch_resilience.sh before its first Bazel command: a network error
           while Bazel fetches something then gets a second try and does not stop a merge. This holds for every
           workflow of the merge queue or of pushes to main, but the ones in NO_FETCH_CHECK. Not for a job that only
           reports (`continue-on-error`); its red stops nothing.
Offline; needs PyYAML (the matrices use YAML anchors).
"""
import json
import pathlib
import re
import shlex
import sys

import yaml

ROOT = pathlib.Path(__file__).resolve().parents[2]
HERE = ".github/workflows/ci_parts_test.py"
# The only name of such a file: the pre-commit hook of this test runs when one changes.
PATTERN_FILE = "test_targets.txt"

DISPATCH = "runs on a dispatch that asks for it, never gates"
NEXT_BAZEL = "a forecast for the next Bazel: nightly and dispatch, never gates"
FAIL_FAST = "watches a merge_group run to cancel it on first failure; needing it in conclusion would deadlock"
# The form of `replace_in_files` for each module's e2e runner, and what stands before the keys that its parser takes (`shapes`)
PARSERS = {
    "rules_dart": (dict, {"spec": "_topLevelKeys = ", "command": "_commandKeys = ", "expect": "_expectKeys = ", "replace_in_files": r"itemMap,\s*const "}),
    "rules_flutter": (list, {"spec": "_allowedRootKeys = ", "command": "_allowedCommandKeys = ", "expect": "_allowedExpectKeys = ", "replace_in_files": "_allowedReplaceFileKeys = "}),
}
NO_FETCH_CHECK = {  # workflows whose jobs may use Bazel without ci_fetch_resilience.sh, and why (`fetches`)
    "dart-full.yaml": "after the merge",
    "flutter-full.yaml": "after the merge",
    "dart-linux-repo-cache.yaml": "saves a cache, and proves nothing",
}
WORKFLOWS = {
    "dart-ci.yaml": {
        "module": "rules_dart",
        "not_needed": {
            "prebuilt-tools": DISPATCH,
            "apple-hooks": DISPATCH,
            "strict": NEXT_BAZEL,
            "last_rc": NEXT_BAZEL,
            "last_rc-windows": NEXT_BAZEL,
            "fail-fast": FAIL_FAST,
        },
        # job -> the jobs that hold the rest of its parts (test-windows-main: the Windows shards that run on main only; the
        # others are those of them that the merge queue also runs, ci-owners.json `windows`)
        "together": {"test-windows": ["test-windows-main", "test-windows-launch", "test-windows-cache", "test-windows-runner"]},
        # job -> the matrix key that numbers its parts
        "targets": {"test": "shard", "test-windows": "shard", "flake-sweep": "part", "strict": "part", "last_rc": "part", "last_rc-windows": "part"},
        # job -> (the `os` of its entries, {absent workspace: reason})
        "folders": {
            "test": ("ubuntu-latest", {}),
            "test-windows": (
                "windows-latest",
                dict.fromkeys(
                    ["build_runner", "closed_outlines", "dev_reload", "kernel_dep_shape", "pub_sources", "pub_workspace"],
                    "Linux only, as before the jobs were split",
                )
                | {"web_test": "runs in pinned chrome-headless-shell, which has no Windows build"},
            ),
            "e2e-floor": (None, dict.fromkeys([".", "dev", "tools"], "has no e2e.yaml, the floor runs specs only")),
        },
        # (workspace, system) -> how many commands of its e2e.yaml no workflow runs there, and why
        "unrun": {
            ("e2e/hermetic_canary", "linux"): (1, "quick-d has its strict build, in an output base of its own instead of after `bazel clean`"),
        },
        # In no matrix: workspace -> the job with steps for it. Most are refusals that a step expects.
        "elsewhere": {
            "e2e/analysis_failure": "quick-c",
            "e2e/coverage": "quick-f",
            "e2e/digest_mismatch": "quick-a",
            "e2e/hermetic_canary": "quick-d",
            "e2e/layering_check": "quick-a",
            "e2e/pub_fetch_powershell": "test-windows",
            "e2e/pub_first_lock": "quick-a",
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
            # Fixtures of dev's gazelle_generation_test: the pub hubs Gazelle reads.
            "dev/testdata/dart_pub_hub_default",
            "dev/testdata/dart_pub_hub_none",
            "dev/testdata/dart_pub_hub_other",
            "dev/testdata/dart_pub_hub_per_package",
            "dev/testdata/dart_pub_hub_two",
            "tools/conformance/overlays/counter",
            "tools/conformance/overlays/dart_pkg",
            "tools/conformance/overlays/flavors_defines",
            "tools/conformance/overlays/large",
        ],
    },
    "flutter-ci.yaml": {
        "module": "rules_flutter",
        "not_needed": {
            "prebuilt-tools": DISPATCH,
            "apple-hooks": DISPATCH,
            "strict": NEXT_BAZEL,
            "last_rc": NEXT_BAZEL,
            "last_rc-macos": NEXT_BAZEL,
            "last_rc-windows": NEXT_BAZEL,
            "fail-fast": FAIL_FAST,
        },
        "targets": {"unit-tests": "part", "flake-sweep": "part"},
        "unrun": {
            ("e2e/hello_world", "macos"): (2, "they need the commands before them, of which the leg hello_world runs a part; they run on Linux"),
            ("e2e/ios_path_plugin", "macos"): (4, "the stages of its legs build and start the same apps with other flags"),
            ("e2e/ios_pods", "macos"): (7, "the stages of its legs build and start the same apps with other flags; the refusal runs on Linux"),
        },
        "folders": {"e2e-linux-android": (None, None), "e2e-linux-small": (None, None)},
        "elsewhere": {
            ".": "unit-tests",
            "e2e/android_example": "flutter-full.yaml",
            "e2e/apple_pin": "e2e-linux-small",
            "e2e/build_hooks": "e2e-linux-small",
            "e2e/build_runner": "e2e-linux-small",
            "e2e/codegen": "e2e-linux-app",
            "e2e/cross_compile_example": "e2e-linux-examples",
            "e2e/custom_release": "e2e-linux-small",
            "e2e/digest_mismatch": "unit-tests",
            "e2e/drive_ios": "flutter-full.yaml",
            "e2e/dual_hub": "e2e-linux-small",
            "e2e/federated_plugins": "e2e-linux-integration",
            "e2e/ffi_example": "e2e-linux-small",
            "e2e/ffi_plugin_example": "e2e-linux-small",
            "e2e/gazelle": "e2e-linux-small",
            "e2e/hello_world": "e2e-linux-app",
            "e2e/integration_ios": "unit-tests",
            "e2e/integration_linux": "e2e-linux-integration",
            "e2e/integration_web": "e2e-linux-integration",
            "e2e/ios_example": "flutter-full.yaml",
            "e2e/ios_framework": "flutter-full.yaml",
            "e2e/ios_lock_refusals": "e2e-linux-small",
            "e2e/ios_mixed": "e2e-linux-small",
            "e2e/ios_path_plugin": "e2e-linux-small",
            "e2e/ios_plugin_matrix": "flutter-full.yaml",
            "e2e/ios_pods": "e2e-linux-small",
            "e2e/ios_spm": "flutter-full.yaml",
            "e2e/ios_spm_model": "flutter-full.yaml",
            "e2e/linux_example": "e2e-linux-examples",
            "e2e/macos_example": "flutter-full.yaml",
            "e2e/min_versions": "e2e-linux-integration",
            "e2e/multi_window_example": "flutter-full.yaml",
            "e2e/plugin_example": "flutter-full.yaml",
            "e2e/pub_cycle_breaks": "flutter-full.yaml",
            "e2e/pub_first_lock": "e2e-linux-small",
            "e2e/pub_flutter_shape_red": "unit-tests",
            "e2e/pub_hosted_escape": "e2e-linux-small",
            "e2e/pub_scc": "e2e-linux-examples",
            "e2e/pub_sources": "e2e-linux-small",
            "e2e/pubspec_assets": "e2e-linux-small",
            "e2e/repro_canary": "quick",
            "e2e/run_home": "e2e-linux-integration",
            "e2e/shared_test_part": "e2e-linux-app",
            "e2e/test_group": "e2e-linux-app",
            "e2e/smoke": "e2e-linux-small",
            "e2e/swiftpm_model_reader": "e2e-linux-small",
            "e2e/test_libs": "e2e-linux-app",
            "e2e/version_all": "e2e-linux-small",
            "e2e/windows_example": "e2e-windows",
        },
        "parts_of_others": [
            # Examples that no workflow ran before this table either.
            "e2e/_overlay_tests/link_hooks",
            "e2e/_overlay_tests/native_assets_synthetic",
            "e2e/ios_plugin_matrix/google_sign_in_app",
        ],
    },
    "dart-full.yaml": {
        "no_conclusion": True,
        "targets": {"flake-sweep-nightly": "part"},
    },
    "flutter-full.yaml": {
        "not_needed": {
            "mac": "only says where the legs run: when it fails, e2e-macos-fallback runs them all",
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


def leg_problems(jobs):
    """Conditions on a matrix value that no entry of the job's matrix has."""
    out = []
    for name, job in jobs.items():
        matrix = (job.get("strategy") or {}).get("matrix")
        # A matrix made by an expression is not known here.
        if not isinstance(matrix, dict) or any(isinstance(v, str) for v in matrix.values()):
            continue
        entries = [matrix] + matrix.get("include", [])
        for part in [job] + job.get("steps", []):
            for key, value in re.findall(r"matrix\.(leg|part|shard) *[!=]= *'([^']*)'", str(part.get("if", ""))):
                have = {str(v) for e in entries if key in e for v in (e[key] if isinstance(e[key], list) else [e[key]])}
                if value not in have:
                    out.append(f"{name}: no entry of the matrix has {key} `{value}`, which `{part.get('name', 'the job')}` asks for")
    return out


def may_run(condition, entry, event=""):
    """Whether a job or a step with this `if` can run for an entry of the matrix, and on this event, which has no inputs.
    What it asks about anything else may be true."""
    text = re.sub(r"^\s*\$\{\{(.*)\}\}\s*$", r"\1", str(condition), flags=re.S)

    def known(m):
        key, word = m.group("key"), m.group("word")
        have = str(entry.get(key, ""))
        return str(have.startswith(word) if m.group("starts") else (have == word) == (m.group("op") == "=="))

    text = re.sub(r"(?P<starts>startsWith\()?matrix\.(?P<key>\w+) *(?:,|(?P<op>[!=]=)) *'(?P<word>[^']*)'(?(starts)\))", known, text)
    if event:
        text = re.sub(r"github\.event_name *([!=]=) *'([^']*)'", lambda m: str((m[2] == event) == (m[1] == "==")), text)
        text = re.sub(r"\binputs\.\w+ *([!=]=) *('[^']*'|true|false)", lambda m: str((m[2] in ("''", "false")) == (m[1] == "==")), text)
        text = re.sub(r"\binputs\.\w+", "False", text)
    before = None
    while text != before:  # a call inside a call
        before, text = text, re.sub(r"[\w.-]+\((?:[^()']|'[^']*')*\)", "Maybe", text)
    text = re.sub(r"[\w.-]+ *(?:[!=]=|[<>]=?) *(?:'[^']*'|[\w.-]+)|\b(?!True\b|False\b)[A-Za-z][\w.-]*", "Maybe", text)
    text = re.sub(r"! *(True|False|Maybe)", lambda m: {"True": "False", "False": "True", "Maybe": "Maybe"}[m[1]], text)
    text = text.replace("Maybe", "True").replace("&&", " and ").replace("||", " or ")
    if not re.fullmatch(r"(True|False|and|or|[()\s])*", text):
        raise ValueError(f"cannot read the condition {condition!r}: write it with ==, !=, &&, || and calls, or teach it to may_run() in {HERE}")
    return eval(text.strip() or "True")  # noqa: S307 (only True, False, and, or, parentheses)


def unrun_problems(jobs):
    """Entries of a matrix that no step tests: the job would be green and have run nothing."""
    out = []
    for name, job in jobs.items():
        matrix = (job.get("strategy") or {}).get("matrix")
        # A matrix made by an expression is not known here.
        if not isinstance(matrix, dict) or any(isinstance(v, str) for v in matrix.values()):
            continue
        # A matrix is a list of entries here, or one list of legs.
        for e in matrix.get("include") or [{"leg": leg} for leg in matrix.get("leg", [])]:
            who = f"{name}: {' '.join(str(e[k]) for k in ('leg', 'shard', 'part') if k in e)}"
            steps = [x for x in job.get("steps", []) if "run" in x and may_run(x.get("if", ""), e)]
            # What a step uses: `${{ matrix.x }}` in its command, or through a variable that the command reads.
            uses = []
            for x in steps:
                env = {k for k, v in (x.get("env") or {}).items() if re.search(r"\$\{?%s\b" % re.escape(k), x["run"])}
                uses.append(x["run"] + "".join(str(x["env"][k]) for k in env))
            for wanted in (["folders", "commands"], ["folders"], ["targets"], ["target_filter"], ["target_filter_rest"]):
                # `fromJSON(toJSON(matrix)).x`: a key that not every job sharing the steps has (actionlint).
                if all(k in e for k in wanted) and not any(all(f"matrix.{k}" in u or f"toJSON(matrix)).{k}" in u for k in wanted) for u in uses):
                    out.append(f"{who}: no step runs its {' and '.join(wanted)}")
            if "leg" in e and "folders" not in e and not any("matrix.leg" in str(x.get("if", "")) and "bazel" in x["run"] for x in steps):
                out.append(f"{who}: no step is for this leg")
    return out


def elsewhere_problems(jobs, elsewhere, in_matrices, not_needed):
    """Workspaces outside the matrices whose job does not mention them in a step, or does not gate."""
    out = []
    for w, job in elsewhere.items():
        if job.endswith(".yaml"):
            path = ROOT / ".github" / "workflows" / job
            base = w.rpartition("/")[2]
            lines = path.read_text(encoding="utf-8").splitlines() if path.is_file() else []
            if not any(re.search(rf"(?<![\w-]){re.escape(base)}(?![\w-])", x) for x in lines if not x.lstrip().startswith("#")):
                out.append(f"{job} does not name the workspace {w}")
            if w in in_matrices:
                out.append(f"elsewhere: {w} is in a matrix")
            continue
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


# The tag `manual` alone, not one that contains the word. (No backslash and no `$`: a spec's `run` is one shell-like line.)
MANUAL = "attr('tags', '[^a-z0-9_-]manual[^a-z0-9_-]', //...)"
LIST = re.compile(r"^(//\.\.\. except )?filter\('([^']+)', //\.\.\.\) except " + re.escape(MANUAL) + "$")


def half_problems(jobs):
    """Steps that take their targets from such a query in `TARGETS`: the job has a step for the other half too."""
    out = []
    for name, job in jobs.items():
        texts = [str((step.get("env") or {}).get("TARGETS", "")) for step in job.get("steps", [])]
        got = {(m.group(2), bool(m.group(1))) for m in map(LIST.match, texts) if m}
        out += [f"{name}: a step tests one half of `//...` ({p}), none the other" for p, rest in got if (p, not rest) not in got]
        out += [f"{name}: `TARGETS` is not the list of a `filter` or of its rest: {t}" for t in texts if "filter(" in t and not LIST.match(t)]
    return out


def query_lists(commands):
    """{file: (label pattern, whether it is the rest)} of the lists the spec's queries write, None for another query."""
    out = {}
    for run in commands.values():
        words = shlex.split(run)
        files = [w.partition("=")[2] for w in words if w.startswith("--output_file=")]
        if words[:2] == ["bazel", "query"] and files:
            got = LIST.match(words[2])
            out[files[0]] = (got.group(2), bool(got.group(1))) if got and len(words) == 4 and files[0] not in out else None
    return out


def spec_problems(commands, read):
    """commands: {name: run}; read(path) is the text of a file of the workspace, or None."""
    out = []
    lists = query_lists(commands)
    tested = {f for run in commands.values() if run.startswith("bazel test ") for f in re.findall(r"--target_pattern_file[= ](\S+)", run)}
    for path, parts in lists.items():
        if parts is None:
            out.append(f"{path}: not the list of a `filter` or of the rest of `//...`, less the manual targets")
        elif path not in tested:
            out.append(f"{path}: no command tests this list")
        elif (parts[0], not parts[1]) not in [lists[f] for f in tested if f in lists]:
            out.append(f"{path}: no command tests the other half of `//...`")
    patterns = {}
    for name, run in commands.items():
        words = shlex.split(run)
        if words[:1] == ["bazel"] and len(words) > 1:
            patterns[name] = (words[1], [w for w in words[2:] if w.startswith("//")])
    for name, run in commands.items():
        for path in re.findall(r"--target_pattern_file[= ](\S+)", run):
            if path in lists:
                continue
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


def read_spec(folder, name="e2e.yaml"):
    """{command name: its `run`, or its `args` as one line}, of `e2e.yaml` or another spec of the folder (`--spec`)"""
    spec = yaml.safe_load((folder / name).read_text(encoding="utf-8"))
    return {c["name"]: c["run"] if "run" in c else shlex.join(c["args"]) for c in spec["commands"]}


def parser_of(module):
    """The source of the parser of the module's e2e runner; empty when it is no longer there"""
    path = ROOT / module / "tools/e2e_runner/lib/spec.dart"
    return path.read_text(encoding="utf-8") if path.is_file() else ""


def shape_problems(specs, module, source):
    """What the module's e2e runner refuses in `specs`, {name: the parsed file}, by the keys in the `source` of its parser"""
    form, places = PARSERS[module]
    source = re.sub(r"//.*", "", source)
    found = {part: re.findall(r"\b" + before + r"\{([^}]*)\}", source) for part, before in places.items()}
    keys = {part: set(re.findall(r"'(\w+)'", lists[0])) if len(lists) == 1 else set() for part, lists in found.items()}
    lost = [part for part, names in keys.items() if not names]
    if lost:
        return [f"{module}/tools/e2e_runner/lib/spec.dart: this check no longer finds the one list of the keys that the parser takes in {', '.join(lost)}: correct PARSERS in {HERE}"]
    out = []
    for name, spec in specs.items():
        parts = [("spec", name, spec)]
        for command in spec["commands"]:
            where, edits = f"{name}: {command['name']}", command.get("replace_in_files") or form()
            if not isinstance(edits, form):
                out.append(f"{where}: `replace_in_files` must be {'a map of path: [{find, replace}]' if form is dict else 'a list of {path, from, to}'} for the runner of {module}")
                edits = form()
            entries = [e for changes in edits.values() for e in changes] if form is dict else edits
            parts += [("command", where, command), ("expect", where, command.get("expect") or {}), *(("replace_in_files", where, e) for e in entries)]
        for part, where, given in parts:
            if set(given) - keys[part] or (part == "replace_in_files" and set(given) != keys[part]):
                out.append(f"{where}: {part} has the keys {sorted(given)}, the runner of {module} takes {sorted(keys[part])}")
    return out


def filter_problems(entries, key):
    """Entries that split one `targets` set with `target_filter` / `target_filter_rest` cover both halves."""
    out, pairs, plain = [], {}, {}
    for e in entries:
        tf = e.get("target_filter")
        rest = e.get("target_filter_rest")
        if "targets" not in e:
            if tf is not None or rest is not None:
                out.append(f"{key} {e[key]}: `target_filter` / `target_filter_rest` require `targets`")
            continue
        targets = tuple(e["targets"].split())
        if rest is not None and not tf:
            out.append(f"{key} {e[key]}: `target_filter_rest` requires `target_filter`")
            continue
        if tf:
            pairs.setdefault((targets, tf), []).append((e[key], bool(rest)))
        else:
            plain.setdefault(targets, []).append(e[key])
    for (targets, tf), parts in pairs.items():
        if sorted(r for _, r in parts) != [False, True]:
            out.append(f"targets {' '.join(targets)} with filter {tf!r}: expected both halves (rest=false and rest=true), got {parts}")
    for targets, names in plain.items():
        if len(names) > 1:
            out.append(f"targets {' '.join(targets)} repeated without `target_filter` in {names}")
    for targets in sorted(set(plain) & {t for t, _ in pairs}):
        out.append(f"targets {' '.join(targets)} appears both with and without `target_filter`")
    return out


def system_of(job, entry):
    on = str(job.get("runs-on", ""))
    on = (on + str(entry.get("os", "")) if "matrix.os" in on else on).lower()
    # `route` picks the Mac of the full workflows.
    return "macos" if "macos" in on or "route.outputs" in on else "windows" if "windows" in on else "linux"


def entries_of(job, text):
    """The entries of the job's matrix. A matrix made by an expression has the lines `{"tier": ...}` of the workflow, less
    the tier `extra`, which starts only on request."""
    matrix = (job.get("strategy") or {}).get("matrix") or {}
    if isinstance(matrix, str):
        lines = [json.loads(x.strip().rstrip(",")) for x in text.splitlines() if x.strip().startswith('{"tier"')]
        return [x for x in lines if x["tier"] != "extra"]
    return (matrix.get("include") or []) + [{k: v} for k, vs in matrix.items() if k != "include" and isinstance(vs, list) for v in vs] or [{}]


def steps_of(jobs, text, skip, events):
    """(system, matrix entry, step, its commands) for each step with `run` that an entry of a matrix reaches on an event"""
    for name, job in jobs.items():
        for entry in entries_of(job, text) if name not in skip else []:
            for step in job.get("steps", []):
                named = re.search(r"contains\(matrix\.named, '([^']*)'\)", str(step.get("if", "")))
                if "run" not in step or (named and named.group(1) not in entry.get("named", "")):
                    continue
                if not any(may_run(job.get("if", ""), entry, e) and may_run(step.get("if", ""), entry, e) for e in events):
                    continue
                run = re.sub(r"\$\{\{ *matrix\.(\w+) *\}\}", lambda m, e=entry: str(e.get(m.group(1), "")), step["run"])
                lines = [x for x in run.replace("\\\n", " ").splitlines() if not x.lstrip().startswith("#")]
                yield system_of(job, entry), entry, step, lines


def runner_calls(entry, lines):
    """(folder, spec, the commands or None for all) of each call of the e2e runner"""
    loops = dict(re.findall(r"\bfor (\w+) in ([^;$]*);", "\n".join(lines)))
    for line in lines:
        found = re.search(r'--workspace=("?)([^\s"]+)\1', line)
        if not found:
            continue
        folder = found.group(2).removeprefix("../")
        only = {a or b for a, b in re.findall(r'"--command=([^"$]+)"|--command=([^\s"$]+)', line)} or None
        folders = [folder]
        if "$" in folder:
            variable = re.search(r"\$\{?(\w+)\}?", folder)
            if variable.group(1) in loops:
                folders = [folder.replace(variable.group(0), x) for x in loops[variable.group(1)].split()]
            else:
                folders = entry.get("folders", "").split()
                only = set(entry["commands"].split()) if "commands" in entry else None
        spec = re.search(r"--spec=\S*/([\w.]+)", line)
        yield from ((x, spec.group(1) if spec else "e2e.yaml", only) for x in folders)


def ran(steps):
    """What the steps run: {(system, folder, spec): [commands or None]} and [(system, folder, text of a step by hand)]"""
    calls, by_hand = {}, []
    for system, entry, step, lines in steps:
        text = "\n".join(lines)
        for folder, spec, only in runner_calls(entry, lines) if "e2e_runner" in text else []:
            calls.setdefault((system, folder, spec), []).append(only)
        for folder in set(re.findall(r"\be2e/\w+", f"{step.get('working-directory', '')}\n" + "\n".join(re.findall(r"\bcd [^\n]*", text)))):
            by_hand.append((system, folder, text))
        # The step that tests whole workspaces: `folder:all`.
        if "GENERIC" in (step.get("env") or {}):
            by_hand += [(system, f"e2e/{x.partition(':')[0]}", "bazel test //... --test_output=errors") for x in entry.get("generic", "").split() if x.endswith(":all")]
    return calls, by_hand


def unrun(spec, folder, name, calls, by_hand):
    """{(command, its system or None)} that nothing runs"""
    out = set()
    for command in spec["commands"]:
        line = command["run"] if "run" in command else shlex.join(command["args"])
        words = [x for x in line.split() if x.startswith(("//", ":", "@", "--")) or x in ("-c", "dbg", "opt")]
        for system in command.get("os") or [None]:
            here = [only for (s, f, n), all_ in calls.items() for only in all_ if system in (None, s) and (f, n) == (folder, name)]
            hand = any(system in (None, s) and f == folder and all(w in text.split() for w in words) for s, f, text in by_hand)
            if not hand and not any(only is None or command["name"] in only for only in here):
                out.add((command["name"], system))
    return out


def unrun_reasons(left, reasons):
    """`left`: {folder: {(command, system)}} that nothing runs; `reasons`: {(folder, system): (how many, why)}"""
    out, count = [], {}
    for folder, commands in left.items():
        for command, system in commands:
            count.setdefault((folder, system), []).append(command)
    for key, commands in sorted(count.items(), key=str):
        folder, system = key
        listed = reasons.get(key, (0,))[0]
        where = f"on {system}" if system else "on any system"
        if listed > len(commands):
            out.append(f"{folder}/e2e.yaml: `unrun` in {HERE} has {listed} commands {where}, {len(commands)} are left: correct the number")
        elif listed < len(commands):
            out.append(
                f"{folder}/e2e.yaml: no workflow step that this check can read runs {len(commands)} command(s) {where}, and {listed} of them have a reason: {'; '.join(sorted(commands))}. "
                f"Start them with the e2e runner in a job {where} that runs in the queue, on main or nightly: copy a step with `--workspace=` from there, set it to {folder}, and name single commands with \"--command=<name>\". "
                f"If that is not possible, say why in `unrun` in {HERE}"
            )
    return out + [f"{key[0]}/e2e.yaml: a workflow runs all of it on {key[1]} now, take its line out of `unrun` in {HERE}" for key in reasons if key not in count]


def fetch_problems(jobs):
    """Linux jobs that use Bazel without the second try for a fetch that failed on the network."""
    out = []
    for name, job in jobs.items():
        systems = str(job.get("runs-on")) + json.dumps(job.get("strategy", {}))
        if "ubuntu" not in systems or job.get("continue-on-error") is True:
            continue
        for step in job.get("steps", []):
            run = "\n".join(line for line in str(step.get("run", "")).splitlines() if not line.lstrip().startswith("#"))
            if "ci_fetch_resilience.sh" in run:
                break
            if re.search(r"(^|[\s;&|(!])bazel\s(?!shutdown)", run, re.M):
                out.append(f"{name}: add the step `run: .github/scripts/ci_fetch_resilience.sh` after setup-bazel (before `{step.get('name', run[:40])}`): else one network error of a download fails the job")
                break
        else:
            if any("setup-bazel@" in str(step.get("uses")) for step in job.get("steps", [])):
                out.append(f"{name}: uses setup-bazel, but no step calls .github/scripts/ci_fetch_resilience.sh")
    return out


def pattern_file_problems(jobs):
    """Every `bazel test --target_pattern_file` in a workflow must pass `--skip_incompatible_explicit_targets`."""
    out = []
    for name, job in jobs.items():
        for step in job.get("steps", []):
            joined = re.sub(r"\\\n", " ", str(step.get("run", "")))
            for line in joined.splitlines():
                if "--target_pattern_file" in line and re.search(r"\bbazel\b.*\btest\b", line) and "--skip_incompatible_explicit_targets" not in line:
                    out.append(f"{name}: `{step.get('name', 'step')}` uses `--target_pattern_file` without `--skip_incompatible_explicit_targets`")
    return out


def check(name, conf):
    """All problems of one workflow file."""
    jobs = yaml.safe_load((ROOT / ".github" / "workflows" / name).read_text(encoding="utf-8"))["jobs"]
    fails = ([] if conf.get("no_conclusion") else needs_problems(jobs, conf["not_needed"])) + leg_problems(jobs) + unrun_problems(jobs) + half_problems(jobs) + pattern_file_problems(jobs)
    for job, more in conf.get("together", {}).items():
        # One set of parts in several jobs (some of them run on main only): the checks below see them as one job.
        both = [e for j in (job, *more) for e in jobs[j]["strategy"]["matrix"]["include"]]
        jobs = {**jobs, job: {**jobs[job], "strategy": {**jobs[job]["strategy"], "matrix": {"include": both}}}}
    for job, key in conf.get("targets", {}).items():
        include = jobs[job]["strategy"]["matrix"]["include"]
        if len({e[key] for e in include}) != len(include):
            fails.append(f"{job}: two entries have the same {key}")
        for e in include:
            # A part is the root workspace alone, and the root workspace never runs without its part.
            if "folders" in e and (e["folders"].split() == ["."]) != ("targets" in e):
                fails.append(f"{job}: {key} {e[key]}: `targets` belongs to the folder `.` and to it alone")
        fails += [f"{job}: {p}" for p in target_problems({str(e[key]): e["targets"].split() for e in include if "targets" in e})]
        fails += [f"{job}: {p}" for p in filter_problems(include, key)]
    if "folders" not in conf:
        return fails
    module = ROOT / conf["module"]
    calls, by_hand = {}, []
    for file, skip in ((name, conf["not_needed"]), (name.replace("-ci", "-full"), {})):
        text = (ROOT / ".github" / "workflows" / file).read_text(encoding="utf-8")
        workflow = yaml.safe_load(text)
        # YAML reads the key `on` as true.
        events = set(workflow[True]) - {"workflow_dispatch", "workflow_call"}
        more, hand = ran(steps_of(workflow["jobs"], text, skip, events))
        by_hand += hand
        for key, value in more.items():
            calls.setdefault(key, []).extend(value)
    left = {}
    for path in sorted(module.glob("e2e/*/e2e*.yaml")):
        folder = f"e2e/{path.parent.name}"
        missing = unrun(yaml.safe_load(path.read_text(encoding="utf-8")), folder, path.name, calls, by_hand)
        if missing:
            left.setdefault(folder, set()).update(missing)
    fails += unrun_reasons(left, conf["unrun"])
    skip = re.compile(r"(^|/)(bazel-[^/]*|node_modules|\.[^/]+)(/|$)")
    found = {p.parent.relative_to(module).as_posix() for p in module.rglob("MODULE.bazel")}
    workspaces = {w for w in found if w == "." or not skip.search(w)} - set(conf["parts_of_others"])
    fails += [f"parts_of_others: {w} is no workspace" for w in conf["parts_of_others"] if w not in found]
    matrices = {}
    for job, (os_name, _) in conf["folders"].items():
        entries = jobs[job]["strategy"]["matrix"]["include"]
        if conf["folders"][job][1] is None:
            # The workspaces of the other entries are named by their steps (`elsewhere`).
            entries = [e for e in entries if "folders" in e]
        include = [e for e in entries if e.get("os") == os_name]
        if len(include) != len(entries):
            fails.append(f"{job}: an entry is not for {os_name}")
        matrices[job] = {f for e in include for f in e["folders"].split()}
        fails += [f"{job}: {p}" for p in command_problems(include, lambda f: list(read_spec(module / f)))]
    elsewhere = conf["elsewhere"]
    fails += elsewhere_problems(jobs, elsewhere, set().union(*matrices.values()), conf["not_needed"])
    nowhere = workspaces - set(elsewhere) - set().union(*matrices.values())
    for job, (_, absent) in conf["folders"].items():
        if absent is None:
            fails += [f"{job}: {f} is no workspace" for f in sorted(matrices[job] - workspaces)]
            continue
        nowhere = set()
        named = {w if w in (".", "dev", "tools") else f"e2e/{w}" for w in absent}
        fails += [f"{job}: {p}" for p in folder_problems(matrices[job], workspaces - set(elsewhere), named)]
    fails += [f"the workspace {w} is in no matrix and not in `elsewhere`" for w in sorted(nowhere)]
    specs = sorted(module.glob("e2e/*/e2e*.yaml"))
    loaded = {str(s.relative_to(module)): yaml.safe_load(s.read_text(encoding="utf-8")) for s in specs}
    fails += shape_problems(loaded, conf["module"], parser_of(conf["module"]))
    for spec in specs:

        def read(path, base=spec.parent):
            return (base / path).read_text(encoding="utf-8") if (base / path).is_file() else None

        fails += [f"{spec.relative_to(module)}: {p}" for p in spec_problems(read_spec(spec.parent, spec.name), read)]
    return fails


def selftest():
    """Each check accepts a good case and refuses the bad ones."""

    def shards(*entries):
        return [{"shard": i, "folders": f, **({"commands": c} if c else {})} for i, (f, c) in enumerate(entries)]

    def names(_):
        return ["x", "y"]

    def jobs(*needs):
        return {"a": {}, "b": {}, "extra": {}, "conclusion": {"needs": list(needs)}}

    def legs(*names):
        steps = [{"if": f"always() && matrix.leg == '{n}'"} for n in names]
        return {"j": {"strategy": {"matrix": {"include": [{"leg": "a"}, {"leg": "b"}]}}, "steps": steps}}

    build = 'load("//x:defs.bzl", "dart_test")\n\ndart_test(\n    name = "first",\n)\n\ngo_binary(\n    name = "bin",\n)\n\n'
    build += 'dart_test(\n    name = "odd",\n)\n\nexports_files(["a"])\n\ndart_test(name = "short")\n'

    def spec(lines, other="bazel build //:all"):
        files = {PATTERN_FILE: "\n".join(lines), "BUILD.bazel": build}
        return spec_problems({"rest": f"bazel test --target_pattern_file={PATTERN_FILE}", "root": other}, files.get)

    def halves(one="x", other="x", run="test", manual=f" except {MANUAL}"):
        return spec_problems(
            {
                "list_a": f"bazel query \"filter('^//:{one}', //...){manual}\" --output_file=a.txt",
                "a": "bazel test -c dbg --target_pattern_file=a.txt",
                "list_b": f"bazel query \"//... except filter('^//:{other}', //...){manual}\" --output_file=b.txt",
                "b": f"bazel {run} --target_pattern_file=b.txt",
            },
            {}.get,
        )

    def runs(condition, run="bazel test x ${{ matrix.folders }} ${{ matrix.commands }}", **entry):
        entry = entry or {"leg": "web js", "folders": "e2e/w", "commands": "js"}
        return unrun_problems({"j": {"strategy": {"matrix": {"include": [entry]}}, "steps": [{"if": condition, "run": run}]}})

    def half_steps(*starts):
        return {"j": {"steps": [{"env": {"TARGETS": f"{start}filter('a', //...) except {MANUAL}"}} for start in starts]}}

    def left(run, on="ubuntu-latest", matrix="", os=("linux",), when="", **step):
        """What is left of a spec with one command after a job with one step"""
        job = {"runs-on": on, "if": when, "strategy": {"matrix": matrix}, "steps": [{"run": run, **step}]}
        spec = {"commands": [{"name": "t", "run": "bazel test -c opt //:t", **({"os": list(os)} if os else {})}]}
        lines = '          {"tier":"nightly","named":" w ","specs":"v w","generic":"w:all"},\n          {"tier":"extra","named":" z "}'
        return unrun(spec, "e2e/w", "e2e.yaml", *ran(steps_of({"j": job, "off": job}, lines, {"off"} if on else {"j", "off"}, ["push", "schedule"])))

    def shape(module, command, change=lambda source: source):
        spec = {"schema": "", "commands": [{"name": "t", "run": "bazel test //:t", **command}]}
        return shape_problems({"e2e.yaml": spec}, module, change(parser_of(module)))

    def lost(module, part, change):
        return [p for p in shape(module, {}, change) if f"no longer finds the one list of the keys that the parser takes in {part}:" in p]

    of_dart, of_flutter = {"replace_in_files": {"a": [{"find": "x", "replace": "y"}]}}, {"replace_in_files": [{"path": "a", "from": "x", "to": "y"}]}
    call = "bazel run //e2e_runner -- --workspace=e2e/w --bazel=bazel"
    here = {"working-directory": "e2e/w"}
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
        ("a step in another workflow", elsewhere_problems({}, {"e2e/ios_pods": "flutter-full.yaml"}, set(), {}), True),
        ("a step in no workflow", elsewhere_problems({}, {"e2e/nowhere": "flutter-full.yaml"}, set(), {}), False),
        ("legs", leg_problems(legs("a", "b")), True),
        ("a step for the leg", runs("startsWith(matrix.leg, 'web ')"), True),
        ("a step for every leg", runs("${{ !cancelled() && (github.event_name == 'push' || matrix.leg != 'web js') }}"), True),
        ("no step for the leg", runs("always() && startsWith(matrix.leg, 'wasm ')"), False),
        ("a step that takes no command", runs("", run="bazel test ${{ matrix.folders }}"), False),
        ("a leg without folders", runs("matrix.leg == 'x'", run="bazel test //...", leg="x"), True),
        ("a leg without folders or a step", runs("matrix.leg == 'y'", run="bazel test //...", leg="x"), False),
        ("a list of legs without a step", unrun_problems({"j": {"strategy": {"matrix": {"leg": ["x"]}}, "steps": [{"run": "bazel test //..."}]}}), False),
        ("a part nobody tests", runs("", run="bazel test //...", part="1", targets="//a"), False),
        ("a target_filter pair", filter_problems([{"shard": 1, "targets": "//a:all", "target_filter": "^//a:[a-i]"}, {"shard": 2, "targets": "//a:all", "target_filter": "^//a:[a-i]", "target_filter_rest": True}], "shard"), True),
        ("a target_filter missing its rest", filter_problems([{"shard": 1, "targets": "//a:all", "target_filter": "^//a:[a-i]"}], "shard"), False),
        ("a target_filter_rest without target_filter", filter_problems([{"shard": 1, "targets": "//a:all", "target_filter_rest": True}], "shard"), False),
        ("stray target_filter without targets", filter_problems([{"shard": 1, "folders": "e2e/x", "target_filter": "^//a"}], "shard"), False),
        ("stray target_filter_rest without targets", filter_problems([{"shard": 1, "folders": "e2e/x", "target_filter_rest": True}], "shard"), False),
        ("duplicate targets without target_filter", filter_problems([{"shard": 1, "targets": "//a:all"}, {"shard": 2, "targets": "//a:all"}], "shard"), False),
        ("targets both filtered and unfiltered", filter_problems([{"shard": 1, "targets": "//a:all"}, {"shard": 2, "targets": "//a:all", "target_filter": "^//a:[a-i]"}, {"shard": 3, "targets": "//a:all", "target_filter": "^//a:[a-i]", "target_filter_rest": True}], "shard"), False),
        ("target_pattern_file with skip incompatible", pattern_file_problems({"j": {"steps": [{"run": "bazel test --skip_incompatible_explicit_targets --target_pattern_file=t.txt"}]}}), True),
        ("target_pattern_file without skip incompatible", pattern_file_problems({"j": {"steps": [{"run": "bazel test --target_pattern_file=t.txt"}]}}), False),
        ("target_pattern_file build does not need skip incompatible", pattern_file_problems({"j": {"steps": [{"run": "bazel build --target_pattern_file=t.txt"}]}}), True),
        ("a leg that is gone", leg_problems(legs("a", "c")), False),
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
        ("two steps", half_problems(half_steps("", "//... except ")), True),
        ("two steps with the same half", half_problems(half_steps("//... except ", "//... except ")), False),
        ("a step with another query", half_problems(half_steps("", "//... except ", "${{ x }}")), False),
        ("two lists", halves(), True),
        ("two lists that do not match", halves(other="y"), False),
        ("a list that is only built", halves(run="build"), False),
        ("a list of another form", halves(manual=""), False),
        ("a call of the runner", left(call), True),
        ("a call for this command", left(call + ' "--command=t"'), True),
        ("a call for another command", left(call + ' "--command=u"'), False),
        ("a call for another folder", left(call.replace("e2e/w", "e2e/wx")), False),
        ("a call for another spec", left(call + " --spec=e2e/w/e2e_nightly.yaml"), False),
        ("a call in a comment", left("# " + call), False),
        ("a call on another system", left(call, os=("linux", "macos")), False),
        ("a call on any system", left(call, on="windows-latest", os=None), True),
        ("a call in no job that counts", left(call, on=""), False),
        ("a call for the folders of the matrix", left(call.replace("e2e/w", '"../$1"'), matrix={"include": [{"folders": "e2e/v\ne2e/w"}]}), True),
        ("a call for other folders", left(call.replace("e2e/w", '"../$1"'), matrix={"include": [{"folders": "e2e/v"}]}), False),
        ("a call in a loop", left("for ws in ${{ matrix.specs }}; do\n" + call.replace("w ", "$ws "), on="macos-latest", matrix="${{ x }}", os=("macos",)), True),
        ("a leg that is not there", left(call, on="macos-latest", matrix="${{ x }}", os=("macos",), **{"if": "contains(matrix.named, ' x ')"}), False),
        ("a leg that starts only on request", left(call, on="macos-latest", matrix="${{ x }}", os=("macos",), **{"if": "contains(matrix.named, ' z ')"}), False),
        ("a job for every push", left(call, when="(github.event_name != 'pull_request' && needs.c.outputs.d == 'true') && !contains(fromJSON(needs.c.outputs.skip || '[]'), 'j')"), True),
        ("a nightly job", left(call, when="inputs.legs != 'mac' && !inputs.mac && (inputs.legs == '' || inputs.all) && github.event_name == 'schedule'"), True),
        ("a job that starts only on request", left(call, when="github.event_name == 'workflow_dispatch'"), False),
        ("a job that needs an input", left(call, when="needs.c.outputs.n != '0' && inputs.mac"), False),
        ("a job that needs an input of a value", left(call, when="inputs.legs == 'all'"), False),
        ("a step that starts only on request", left(call, **{"if": "github.event_name == 'workflow_dispatch'"}), False),
        ("a job and a step for two events", left(call, when="github.event_name == 'push'", **{"if": "github.event_name != 'push'"}), False),
        ("a step for every other leg", left(call, matrix={"include": [{"leg": "a"}]}, **{"if": "!startsWith(matrix.leg, 'a')"}), False),
        ("a number", left(call, matrix={"include": [{"leg": "a"}]}, **{"if": "strategy.job-index > 0"}), True),
        ("a step by hand", left("bazel --x test //:t -c opt", **here), True),
        ("a step by hand without a flag", left("bazel test //:t", **here), False),
        ("a step by hand elsewhere", left("bazel test -c opt //:t"), False),
        ("a reason", unrun_reasons({"w": {("t", "macos")}}, {("w", "macos"): (1, "")}), True),
        ("a reason for fewer", unrun_reasons({"w": {("t", "macos"), ("u", "macos")}}, {("w", "macos"): (1, "")}), False),
        ("a stale reason", unrun_reasons({}, {("w", "macos"): (1, "")}), False),
        ("a fetch without a second try", fetch_problems({"j": {"runs-on": "ubuntu-latest", "steps": [{"run": "cd x\nbazel test //..."}]}}), False),
        ("a fetch behind another command", fetch_problems({"j": {"runs-on": "ubuntu-latest", "steps": [{"run": "x=$(bazel info)"}, {"run": "../ci_fetch_resilience.sh"}]}}), False),
        ("Bazel only in a script", fetch_problems({"j": {"runs-on": "ubuntu-latest", "steps": [{"uses": "o/setup-bazel@1"}, {"run": "./x.sh"}]}}), False),
        ("a fetch with a second try", fetch_problems({"j": {"runs-on": "ubuntu-latest", "steps": [{"run": "# bazel x"}, {"run": "../ci_fetch_resilience.sh"}, {"run": "bazel test //..."}]}}), True),
        ("a job without Bazel", fetch_problems({"j": {"runs-on": "ubuntu-latest", "steps": [{"run": "echo bazel-bin"}]}}), True),
        ("a job that only reports", fetch_problems({"j": {"runs-on": "ubuntu-latest", "continue-on-error": True, "steps": [{"run": "bazel test //..."}]}}), True),
        ("the edits of rules_dart", shape("rules_dart", of_dart), True),
        ("the edits of rules_flutter", shape("rules_flutter", of_flutter), True),
        ("the edits of rules_flutter in rules_dart", shape("rules_dart", of_flutter), False),
        ("the edits of rules_dart in rules_flutter", shape("rules_flutter", of_dart), False),
        ("an edit without its new text", shape("rules_flutter", {"replace_in_files": [{"path": "a", "from": "x"}]}), False),
        ("an unknown key of a command", shape("rules_dart", {"timeout": 1}), False),
        ("an unknown key of `expect`", shape("rules_flutter", {"expect": {"contains": "x"}}), False),
        ("edits and expectations without a value", shape("rules_dart", {"replace_in_files": None, "expect": None}), True),
        *((f"a parser of {m} whose keys of {part} moved", lost(m, part, lambda s, b=before: re.sub(b, lambda found: "_old" + found[0], s)), False) for m, (_, places) in PARSERS.items() for part, before in places.items()),
        ("a parser that has its lists twice", lost("rules_dart", ", ".join(PARSERS["rules_dart"][1]), lambda s: s * 2), False),
        ("a parser with a key commented out", shape("rules_dart", {"os": ["linux"]}, lambda s: s.replace("'os',", "// 'os',")), False),
        ("a pattern file of another name", spec_problems({"t": "bazel test --target_pattern_file=x.txt"}, {"x.txt": "//..."}.get), False),
    ]
    return [f"selftest: {what} is {'refused: ' + str(out) if good else 'accepted'}" for what, out, good in cases if bool(out) == good]


def main():
    fails = selftest()
    for path in sorted((ROOT / ".github" / "workflows").glob("*.yaml")):
        workflow = yaml.safe_load(path.read_text(encoding="utf-8"))
        events = workflow[True] if isinstance(workflow[True], dict) else {}
        if ("merge_group" in events or "branches" in (events.get("push") or {})) and path.name not in NO_FETCH_CHECK:
            fails += [f"{path.name}: {p}" for p in fetch_problems(workflow["jobs"])]
    for name, conf in WORKFLOWS.items():
        try:
            fails += [f"{name}: {p}" for p in check(name, conf)]
        except ValueError as error:
            fails.append(f"{name}: {error}")
    if fails:
        print("\n".join("FAIL " + f for f in fails))
        return 1
    print("ci_parts_test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
