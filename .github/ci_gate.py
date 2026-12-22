#!/usr/bin/env python3
"""Owner gate for the merge queue: which jobs of a Dart CI or Flutter CI merge group must run?

  ci_gate.py --plan FILE --base COMMIT [--head COMMIT] [--root DIR] [--manifest FILE] [--owners FILE]
      in the job `changes` of a merge group: the jobs to leave out, for $GITHUB_OUTPUT
  ci_gate.py --verify FILE --base COMMIT [--head COMMIT] [--root DIR] [--manifest FILE] [--owners FILE]
      in the job `conclusion`: every job that was left out is still left out when the plan is worked out again
  ci_gate.py
      check (pre-commit): unit tests, ci-owners.json agrees with ci-inputs.json, planted changes, and git diff handling

In a merge group, a job runs only when the files changed between --base and --head have an owner that starts it, or
match a pattern of `windows` in ci-owners.json (the few Windows parts for files where Windows differs). The full
suite runs afterwards on main. A path matching `everything[workflow]`, with no rule (area `*`), with a tag listed in `full`,
or with no known owner makes the plan FULL (every selectable job runs and `skip` is `[]`). Any error exits non-zero with
nothing on stdout so the caller runs everything.

Standard library only; runs with `python3 -I`.
"""
import argparse
import datetime
import fnmatch
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
MANIFEST = ".github/ci-inputs.json"
OWNERS = ".github/ci-owners.json"
FILES = ("dart-ci.yaml", "flutter-ci.yaml")


# Copied from ci_select.py (Inputs.pattern and Inputs.area): `python3 -I` does not put the script's folder on sys.path.
def pattern(rule):
    """`**` stands for any characters, `*` for any but `/`, `{w}` for one whole folder name that the area repeats."""
    out = ""
    for piece in re.split(r"(\*\*|\*|\{w\})", rule):
        out += {"**": ".*", "*": "[^/]*", "{w}": "(?P<w>[^/]+)"}.get(piece, re.escape(piece))
    return re.compile(out, re.S)


def area_of(path, rules):
    """The area of a path; "*", an input of every part, when no rule names it."""
    for compiled, area in rules:
        found = compiled.fullmatch(path)
        if found:
            return area.replace("{w}", found["w"]) if "{w}" in area else area
    return "*"


class Plan:
    """Result of planning a merge group run for one workflow."""

    def __init__(self, workflow, selectable, runs, skip, reasons, full=None):
        self.workflow = workflow
        self.selectable = selectable
        self.runs = runs
        self.skip = skip
        self.reasons = reasons  # {job: {tag: [paths...]}}
        self.full = full  # (path, reason) or None


def _is_str_list(value):
    return isinstance(value, list) and all(isinstance(item, str) for item in value)


def _is_str_pairs(value):
    return isinstance(value, list) and all(
        isinstance(item, list) and len(item) == 2 and all(isinstance(s, str) for s in item) for item in value
    )


def _is_str_dict(value):
    return isinstance(value, dict) and all(isinstance(k, str) and isinstance(v, str) for k, v in value.items())


def selectable_jobs(manifest, workflow):
    """Sorted job ids with at least one merge-group part in `parts[workflow]`, less `keep[workflow]["merge_group"]`."""
    keep_all = manifest.get("keep", {})
    if not isinstance(keep_all, dict):
        raise ValueError("manifest `keep` must be an object")
    keep_wf = keep_all.get(workflow, {})
    if not isinstance(keep_wf, dict):
        raise ValueError(f"manifest `keep[{workflow}]` must be an object")
    keep = keep_wf.get("merge_group", [])
    if not _is_str_list(keep):
        raise ValueError(f"manifest `keep[{workflow}][\"merge_group\"]` must be a list of strings")
    keep_set = set(keep)
    parts = manifest["parts"][workflow]
    jobs = {own["job"] for own in parts.values() if own.get("only") in (None, "main")}
    return sorted(jobs - keep_set)


def validate_inputs(workflow, manifest, owners):
    """Validate workflow, manifest, and owners for planning or verifying; raise ValueError on anything unknown or malformed."""
    if workflow not in FILES:
        raise ValueError(f"unknown workflow: {workflow}")
    if not isinstance(manifest, dict):
        raise ValueError("manifest must be a JSON object")
    for key in ("rules", "everything", "parts"):
        if key not in manifest:
            raise ValueError(f"manifest missing required key: {key}")
    if not _is_str_pairs(manifest["rules"]):
        raise ValueError("manifest `rules` must be a list of [pattern, area] strings")
    if not isinstance(manifest["everything"], dict) or workflow not in manifest["everything"]:
        raise ValueError(f"manifest `everything` missing workflow: {workflow}")
    if not _is_str_list(manifest["everything"][workflow]):
        raise ValueError(f"manifest `everything[{workflow}]` must be a list of strings")
    if not isinstance(manifest["parts"], dict) or workflow not in manifest["parts"]:
        raise ValueError(f"manifest `parts` missing workflow: {workflow}")
    parts = manifest["parts"][workflow]
    if not isinstance(parts, dict):
        raise ValueError(f"manifest `parts[{workflow}]` must be an object")
    for part_name, own in parts.items():
        if not isinstance(own, dict) or not isinstance(own.get("job"), str) or not _is_str_list(own.get("reads")):
            raise ValueError(f"manifest part `{part_name}` in {workflow} must have string `job` and list `reads`")
        if "only" in own and own["only"] is not None and not isinstance(own["only"], str):
            raise ValueError(f"manifest part `{part_name}` in {workflow} has invalid `only`")

    if not isinstance(owners, dict):
        raise ValueError("owners must be a JSON object")
    for key in ("core_areas", "subsystems", "by_reads", "gate", "starts"):
        if key not in owners:
            raise ValueError(f"owners missing required key: {key}")
    if not _is_str_dict(owners["core_areas"]):
        raise ValueError("owners `core_areas` must map area strings to tag strings")
    if not _is_str_pairs(owners["subsystems"]):
        raise ValueError("owners `subsystems` must be a list of [pattern, tag] strings")
    for rule, _ in owners["subsystems"]:
        if "{w}" in rule:
            raise ValueError(f"owners `subsystems` pattern must not use {{w}}: {rule}")
    if not _is_str_list(owners["by_reads"]):
        raise ValueError("owners `by_reads` must be a list of strings")
    full_tags = owners.get("full", [])
    if not _is_str_list(full_tags):
        raise ValueError("owners `full` must be a list of strings")
    if not isinstance(owners["gate"], dict) or workflow not in owners["gate"]:
        raise ValueError(f"owners `gate` missing workflow: {workflow}")
    if not _is_str_list(owners["gate"][workflow]):
        raise ValueError(f"owners `gate[{workflow}]` must be a list of strings")
    if not isinstance(owners["starts"], dict):
        raise ValueError("owners `starts` must be an object")

    selectable = selectable_jobs(manifest, workflow)
    selectable_set = set(selectable)
    gate_set = set(owners["gate"][workflow])
    for job in owners["gate"][workflow]:
        if job not in selectable_set:
            raise ValueError(f"owners `gate[{workflow}]` names non-selectable job: {job}")
    for tag, mapping in owners["starts"].items():
        if not isinstance(tag, str) or not isinstance(mapping, dict):
            raise ValueError(f"owners `starts[{tag}]` must be an object mapping workflow to job list or '*'")
        if workflow not in mapping:
            continue
        jobs = mapping[workflow]
        if jobs == "*":
            continue
        if not _is_str_list(jobs):
            raise ValueError(f"owners `starts[{tag}][{workflow}]` must be a list of strings or '*'")
        for job in jobs:
            if job not in selectable_set:
                raise ValueError(f"owners `starts[{tag}][{workflow}]` names non-selectable job: {job}")
            if job not in gate_set:
                raise ValueError(f"owners `starts[{tag}][{workflow}]` names job not in `gate[{workflow}]`: {job}")
    windows = owners.get("windows", {})
    if not isinstance(windows, dict) or not all(_is_str_pairs(rows) for rows in windows.values()):
        raise ValueError("owners `windows` must map a workflow to [pattern, job] strings")
    for rule, job in windows.get(workflow, []):
        if job not in selectable_set:
            raise ValueError(f"owners `windows[{workflow}]` names non-selectable job: {job}")
        if job in gate_set:
            raise ValueError(f"owners `windows[{workflow}]` names a job of `gate[{workflow}]`: {job}")
    pipeline = owners.get("pipeline", [])
    if not _is_str_pairs(pipeline):
        raise ValueError("owners `pipeline` must be a list of [pattern, tag] strings")
    for rule, tag in pipeline:
        if "{w}" in rule:
            raise ValueError(f"owners `pipeline` pattern must not use {{w}}: {rule}")
        if tag not in owners["starts"]:
            raise ValueError(f"owners `pipeline` tag `{tag}` (rule `{rule}`) is not in `starts`")
    return selectable


def compute_plan(workflow, changed, manifest, owners):
    """Map changed paths to a Plan using the manifest and owners data. Pure function used by both --plan and --verify."""
    selectable = validate_inputs(workflow, manifest, owners)
    selectable_set = set(selectable)
    rules = [(pattern(rule), area) for rule, area in manifest["rules"]]
    everything = [pattern(rule) for rule in manifest["everything"][workflow]]
    subsystems = [(pattern(rule), tag) for rule, tag in owners["subsystems"]]
    pipeline = [(pattern(rule), tag) for rule, tag in owners.get("pipeline", [])]
    core_areas = owners["core_areas"]
    by_reads = owners["by_reads"]
    full_tags = set(owners.get("full", []))
    gate_set = set(owners["gate"][workflow])
    starts = owners["starts"]
    windows = [(pattern(rule), job) for rule, job in owners.get("windows", {}).get(workflow, [])]
    merge_parts = [
        own for own in manifest["parts"][workflow].values()
        if own.get("only") in (None, "main") and own["job"] in gate_set
    ]

    reasons = {}
    for path in changed:
        pipe_tag = next((tag for pat, tag in pipeline if pat.fullmatch(path)), None)
        if pipe_tag is not None:
            tag = pipe_tag
            jobs = starts[tag].get(workflow, [])
            if jobs == "*":
                return Plan(workflow, selectable, list(selectable), [], {}, (path, f"its owner {tag} starts every job"))
            jobs = sorted(jobs)
        else:
            if any(pat.fullmatch(path) for pat in everything):
                return Plan(workflow, selectable, list(selectable), [], {}, (path, "an input of every job"))
            area = area_of(path, rules)
            if area == "*":
                return Plan(workflow, selectable, list(selectable), [], {}, (path, "no rule gives it an area"))
            if area in core_areas:
                tag = next((sub for pat, sub in subsystems if pat.fullmatch(path)), core_areas[area])
            else:
                tag = area
            if tag in full_tags:
                return Plan(workflow, selectable, list(selectable), [], {}, (path, f"its area {tag} means every job"))
            if any(fnmatch.fnmatchcase(tag, glob) for glob in by_reads):
                jobs = sorted({own["job"] for own in merge_parts if any(fnmatch.fnmatchcase(tag, g) for g in own["reads"])})
            elif tag in starts:
                jobs = starts[tag].get(workflow, [])
                if jobs == "*":
                    return Plan(workflow, selectable, list(selectable), [], {}, (path, f"its owner {tag} starts every job"))
                jobs = sorted(jobs)
            else:
                return Plan(workflow, selectable, list(selectable), [], {}, (path, f"no owner for tag {tag}"))
        for job in jobs:
            if job in selectable_set:
                paths = reasons.setdefault(job, {}).setdefault(tag, [])
                if path not in paths:
                    paths.append(path)

    # Parts where Windows differs: added to what the owners start, never instead of it.
    for path in changed:
        for pat, job in windows:
            if pat.fullmatch(path):
                paths = reasons.setdefault(job, {}).setdefault("windows", [])
                if path not in paths:
                    paths.append(path)

    runs = sorted(reasons)
    skip = [job for job in selectable if job not in reasons]
    return Plan(workflow, selectable, runs, skip, reasons, None)


def changed_paths(root, base, head="HEAD"):
    """Return the paths changed between `base` and `head` in `root`; renames yield both old and new paths."""
    if base.startswith("-") or head.startswith("-"):
        raise ValueError("commit ref must not start with '-'")
    done = subprocess.run(
        ["git", "-C", root, "-c", "core.quotePath=false", "diff", "--no-renames", "--name-only", "-z", base, head],
        check=True,
        capture_output=True,
    )
    return [p for p in done.stdout.decode("utf-8", errors="surrogateescape").split("\0") if p]


def verify_plan(workflow, changed, manifest, owners, skip, needs):
    """Problems for left-out jobs: each must still be left out by the recomputed plan and end skipped or success."""
    plan = compute_plan(workflow, changed, manifest, owners)
    expected_skip = set(plan.skip)
    problems = []
    for job in skip:
        if job not in expected_skip:
            if plan.full:
                why = f"the plan is FULL ({plan.full[0]}: {plan.full[1]})"
            elif job not in plan.selectable:
                why = "it is not a selectable job of this workflow"
            else:
                tags = ", ".join(sorted(plan.reasons.get(job, {})))
                why = f"it should have run for {tags}"
            problems.append(f"{job}: left out, but {why}")
            continue
        result = needs.get(job, {}).get("result")
        if result not in ("skipped", "success"):
            problems.append(f"{job}: left out, but ended {result}")
    return problems, plan


def format_summary(plan):
    """Markdown summary lines for a gate plan."""
    lines = [f"### Gate: {len(plan.runs)} of {len(plan.selectable)} jobs run"]
    if plan.full:
        path, reason = plan.full
        lines.append(f"FULL: `{path}` ({reason})")
    else:
        for job in plan.runs:
            parts = []
            for tag in sorted(plan.reasons[job]):
                shown = plan.reasons[job][tag][:3]
                extra = len(plan.reasons[job][tag]) - len(shown)
                detail = ", ".join(f"`{p}`" for p in shown) + (f", +{extra} more" if extra > 0 else "")
                parts.append(f"`{tag}` ({detail})")
            lines.append(f"- `{job}`: " + "; ".join(parts))
    left_out = ", ".join(f"`{job}`" for job in plan.skip) if plan.skip else "none"
    lines.append(f"Left out: {left_out}")
    return lines


def summary(lines):
    """Write summary lines to stderr and append them to $GITHUB_STEP_SUMMARY when set."""
    text = "\n".join(lines)
    print(text, file=sys.stderr)
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        with open(path, "a", encoding="utf-8") as out:
            out.write(text + "\n")


def load_json(path):
    with open(path, encoding="utf-8") as file:
        return json.load(file)


def _parse_json_env(name, default, expected_type):
    raw = os.environ.get(name) or default
    value = json.loads(raw)
    if not isinstance(value, expected_type):
        raise ValueError(f"environment variable {name} must be a JSON {expected_type.__name__}")
    return value


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--plan", choices=FILES)
    mode.add_argument("--verify", choices=FILES)
    parser.add_argument("--base")
    parser.add_argument("--head", default="HEAD")
    parser.add_argument("--root", default=ROOT)
    parser.add_argument("--manifest")
    parser.add_argument("--owners")
    args = parser.parse_args()

    if not args.plan and not args.verify:
        import ci_gate_test

        return ci_gate_test.main()

    if not args.base:
        print("ci-gate: --base COMMIT is required with --plan and --verify", file=sys.stderr)
        return 1

    try:
        manifest = load_json(args.manifest or os.path.join(args.root, MANIFEST))
        owners = load_json(args.owners or os.path.join(args.root, OWNERS))
        changed = changed_paths(args.root, args.base, args.head)
        if args.plan:
            plan = compute_plan(args.plan, changed, manifest, owners)
            now = int(datetime.datetime.now(datetime.timezone.utc).timestamp())
            skip_json = json.dumps(plan.skip, separators=(",", ":"))
            summary(format_summary(plan))
            print(f"ci-gate: left out {skip_json}", file=sys.stderr)
            print(f"skip={skip_json}")
            print("proofs={}")
            print(f"planned={now}")
            print("gate=1")
            return 0

        skip = _parse_json_env("SKIP", "[]", list)
        if not all(isinstance(item, str) for item in skip):
            raise ValueError("environment variable SKIP must be a JSON list of strings")
        needs = _parse_json_env("NEEDS", "{}", dict)
        if not all(isinstance(v, dict) for v in needs.values()):
            raise ValueError("environment variable NEEDS must map job ids to objects")
        problems, _ = verify_plan(args.verify, changed, manifest, owners, skip, needs)
        for problem in problems:
            print(f"::error title=Left out by mistake::{problem}")
        state = f"{len(problems)} left out by mistake" if problems else "each allowed by the gate"
        summary([f"Gate: {len(skip)} jobs left out, {state}"])
        return 1 if problems else 0
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as error:
        print(f"ci-gate: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
