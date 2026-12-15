#!/usr/bin/env python3
"""Spreads the test jobs of CI over the repository's test slots, by how long they take.

  runner_slots.py             check (pre-commit, in Dart CI): the workflows agree with runner-slots.json and it is balanced
  runner_slots.py --write     assign the slots anew and write runner-slots.json and the workflows
  runner_slots.py --measure   first take the times from the newest successful runs (gh, about 25 API calls), then --write
  runner_slots.py --report    does the assignment still fit the times of the newest runs? A notice when not, never a failure

A slot is a concurrency group `rb-ci-NN`: one job at a time, the next ones wait without a runner, also those of other
runs. `slots` in runner-slots.json says how many there are; runner-budget.sh counts them with all other groups against
the cap. Jobs of one run on one slot run one after another, so the slot with the most minutes sets the time of the run.
That is why the slots are filled by measured time over both CI workflows together, not by kind of job: 19 Windows jobs on
5 groups of their own took over 20 minutes where this takes about 10.

After a split, a new job or a new part: run --write (the check names a job without a time; give it one in
runner-slots.json, a guess will do, or use --measure once it ran). Needs PyYAML, except --report.
"""
import argparse
import json
import os
import re
import statistics
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
TABLE = os.path.join(HERE, "runner-slots.json")
WORKFLOWS = os.path.join(HERE, "workflows")
PREFIX = "rb-ci-"
GAP = 0.25  # minutes until the next job of a slot has its runner
KEYS = ("leg", "part", "shard", "name")  # the matrix value that tells the jobs of a matrix apart
DRIFT = 1.25  # --report: the same with the newest times
# The runs that count, with their weight. Jobs that only some runs have are named by job id.
PULL_REQUEST, PUSH, NIGHTLY = "a pull request", "a push", "the nightly"
ONLY = {
    "dart-ci.yaml": {"flake-sweep": PUSH, "strict": NIGHTLY, "last_rc": NIGHTLY, "ban-list-lint": None},
    "flutter-ci.yaml": {"flake-sweep": PULL_REQUEST, "strict": NIGHTLY, "last_rc": NIGHTLY},
}
# Weight, and how far over the least that any assignment could do is too far: 2 or 3 jobs to a slot never fit exactly.
SCENARIOS = {
    "a pull request, both modules": (PULL_REQUEST, ("dart-ci.yaml", "flutter-ci.yaml"), 5, 1.15),
    "a pull request, Dart CI only": (PULL_REQUEST, ("dart-ci.yaml",), 10, 1.15),
    "a pull request, Flutter CI only": (PULL_REQUEST, ("flutter-ci.yaml",), 5, 1.15),
    "a push, both modules": (PUSH, ("dart-ci.yaml", "flutter-ci.yaml"), 1, 1.25),
    "the nightly, both modules": (NIGHTLY, ("dart-ci.yaml", "flutter-ci.yaml"), 0.1, 1.4),
}


def entries(job):
    """The matrix entries of a job; [{}] without a matrix, None when only the run knows them."""
    matrix = (job.get("strategy") or {}).get("matrix")
    if matrix is None:
        return [{}]
    if not isinstance(matrix, dict) or any(not isinstance(v, list) for v in matrix.values()):
        return None
    axes = [k for k in matrix if k not in ("include", "exclude")]
    if not axes:
        return matrix["include"]
    return [{axes[0]: v} for v in matrix[axes[0]]] if len(axes) == 1 and len(matrix) == 1 else None


def key_of(rows):
    for key in KEYS:
        values = [str(row.get(key, "")) for row in rows]
        if all(values) and len(set(values)) == len(values):
            return key
    return None


def title(job_id, job, row):
    """The job's name as GitHub shows it."""
    return re.sub(r"\$\{\{ *matrix\.(\w+) *\}\}", lambda m: str(row.get(m[1], "")), str(job.get("name", job_id)))


def group(key, slots):
    """The concurrency group of a job: `slots` maps the matrix value to the slot, or {"": slot} without a matrix."""
    if key is None:
        return PREFIX + slots[""]
    table = json.dumps(slots, separators=(",", ":")).replace("'", "''")
    return f"{PREFIX}${{{{ fromJSON('{table}')[format('{{0}}', matrix.{key})] }}}}"


def pool(workflows):
    """The jobs on slots: {workflow: {name: (job id, matrix key, matrix value)}}, and what is wrong with them."""
    jobs, problems = {}, []
    for workflow in ONLY:
        jobs[workflow] = {}
        for job_id, job in workflows[workflow]["jobs"].items():
            concurrency = job.get("concurrency")
            if not isinstance(concurrency, dict) or not str(concurrency.get("group", "")).startswith(PREFIX):
                continue
            rows = entries(job)
            key = key_of(rows) if rows and rows != [{}] else None
            if rows is None or (key is None and rows != [{}]):
                problems.append(f"{workflow}: {job_id}: no matrix value of {', '.join(KEYS)} tells its jobs apart")
                continue
            for row in rows:
                jobs[workflow][title(job_id, job, row)] = (job_id, key, str(row[key]) if key else "")
    return jobs, problems


def groups(jobs, table):
    """{(workflow, job id): group} from the table's slots."""
    slots = {}
    for workflow, names in jobs.items():
        for name, (job_id, key, value) in names.items():
            slots.setdefault((workflow, job_id, key), {})[value] = table["jobs"][workflow][name]["slot"]
    return {(workflow, job_id): group(key, values) for (workflow, job_id, key), values in slots.items()}


def runs_in(workflow, job_id, scenario):
    event, workflows, _, _ = SCENARIOS[scenario]
    only = ONLY[workflow].get(job_id, "any")
    return workflow in workflows and only in ("any", event)


def walls(items, count):
    """{scenario: (minutes of the fullest slot, the least any assignment could reach)}; items: (minutes, scenarios, slot)."""
    out = {}
    for scenario in SCENARIOS:
        loads, longest = {}, 0
        for minutes, scenarios, slot in items:
            if scenario in scenarios:
                loads[slot] = loads.get(slot, 0) + minutes + GAP
                longest = max(longest, minutes + GAP)
        out[scenario] = (max(loads.values(), default=0), max(longest, sum(loads.values()) / count))
    return out


def assign(work, count):
    """Slots (0 ...) for work = [(minutes, scenarios)]: the longest first, each on the emptiest slot, then moves and
    swaps at random, less and less often to the worse. The same input gives the same slots: it brings its own random
    numbers. The cost of a slot grows with a high power of its minutes, so the fullest slots of every scenario count."""
    names = list(SCENARIOS)
    best = {}
    for s in names:
        times = [minutes + GAP for minutes, scenarios in work if s in scenarios]
        best[s] = max([sum(times) / count, *times, GAP])
    share = [[(minutes + GAP) / best[s] if s in scenarios else 0.0 for s in names] for minutes, scenarios in work]
    weight = [SCENARIOS[s][2] for s in names]

    def cost(load):
        return sum(w * v**20 for w, v in zip(weight, load))

    load = [[0.0] * len(names) for _ in range(count)]
    place = [0] * len(work)
    for i in sorted(range(len(work)), key=lambda i: (-work[i][0], i)):
        place[i] = min(range(count), key=lambda slot: (cost([a + b for a, b in zip(load[slot], share[i])]), slot))
        load[place[i]] = [a + b for a, b in zip(load[place[i]], share[i])]
    state = 1
    total = current = sum(map(cost, load))
    kept = list(place)
    steps = 1500 * len(work)
    for step in range(steps if len(work) > count else 0):
        state = state * 48271 % 2147483647
        i = state % len(work)
        state = state * 48271 % 2147483647
        a = place[i]
        j = None
        if state % 2:
            b = state // 2 % count
        else:
            j = state // 2 % len(work)
            b = place[j]
        if a == b:
            continue
        back = share[j] if j is not None else [0.0] * len(names)
        new_a = [x - y + z for x, y, z in zip(load[a], share[i], back)]
        new_b = [x + y - z for x, y, z in zip(load[b], share[i], back)]
        change = cost(new_a) + cost(new_b) - cost(load[a]) - cost(load[b])
        state = state * 48271 % 2147483647
        if change > 0 and change > 3 * (1 - step / steps) ** 4 * (state / 2147483647):
            continue
        load[a], load[b], place[i] = new_a, new_b, b
        if j is not None:
            place[j] = a
        current += change
        if current < total - 1e-9:
            total, kept = current, list(place)
    return kept


def items_of(table, jobs):
    out = []
    for workflow, names in jobs.items():
        for name, (job_id, _, _) in names.items():
            job = table["jobs"][workflow][name]
            out.append((job["minutes"], [s for s in SCENARIOS if runs_in(workflow, job_id, s)], job["slot"]))
    return out


def check(workflows, table):
    """Problems, and the lines that say how long runs take."""
    jobs, problems = pool(workflows)
    for workflow, names in jobs.items():
        known = table["jobs"].get(workflow, {})
        problems += [f"{workflow}: no time for '{n}' in runner-slots.json" for n in names if n not in known]
        problems += [f"{workflow}: runner-slots.json has '{n}', which is no job on a slot" for n in known if n not in names]
        allowed = {f"{i:02d}" for i in range(1, table["slots"] + 1)}
        problems += [f"{workflow}: '{n}' is on slot {j['slot']} of {table['slots']}" for n, j in known.items() if j["slot"] not in allowed]
    if problems:
        return problems, []
    for (workflow, job_id), want in groups(jobs, table).items():
        if workflows[workflow]["jobs"][job_id]["concurrency"]["group"] != want:
            problems.append(f"{workflow}: the group of {job_id} is not the one of runner-slots.json")
    lines = []
    for scenario, (fullest, best) in walls(items_of(table, jobs), table["slots"]).items():
        lines.append(f"{scenario}: the fullest of {table['slots']} slots has {fullest:.1f} min, the best possible is {best:.1f}")
        if fullest > best * SCENARIOS[scenario][3]:
            problems.append(f"not balanced: {lines[-1]}")
    return problems, lines


def load(names=tuple(ONLY)):
    import yaml

    return {name: yaml.safe_load(open(os.path.join(WORKFLOWS, name), encoding="utf-8")) for name in names}


def gate_problems(workflows):
    """A release gate waits for hours for the runs it started. A job in its group would wait as long, and the gate would
    wait for itself if that job is part of such a run."""
    users = {}
    for workflow, content in workflows.items():
        for job_id, job in (content.get("jobs") or {}).items():
            concurrency = job.get("concurrency")
            name = concurrency.get("group") if isinstance(concurrency, dict) else concurrency
            users.setdefault(str(name), []).append((workflow, job_id))
    out = []
    for name, jobs in users.items():
        gates = [j for j in jobs if j[1] == "gate" and j[0].endswith("-release.yaml")]
        # The tag workflow's job `proof` is the same gate before the tag: it ends before the other one starts.
        others = [j for j in jobs if j not in gates and j != (gates[0][0].replace("-release", "-tag"), "proof")] if gates else []
        if gates and (others or len(gates) > 1 or name == "None" or "${{" in name):
            out.append(f"{gates[0][0]}: the group {name} of its gate must be its own, but has {', '.join('#'.join(j) for j in jobs)}")
    return out


def foreign_problems(workflows):
    """A job on a slot that the table does not know makes every job of that slot wait, and no time here would show it."""
    known = {(w, job_id) for w, names in pool({w: workflows.get(w, {"jobs": {}}) for w in ONLY})[0].items() for job_id, _, _ in names.values()}
    out = []
    for workflow, content in workflows.items():
        for job_id, job in [("the workflow itself", content), *(content.get("jobs") or {}).items()]:
            # GitHub does not tell the case of a group's letters apart.
            if PREFIX in json.dumps(job.get("concurrency")).lower() and (workflow, job_id) not in known:
                out.append(f"{workflow}: {job_id}: the {PREFIX} groups are only for the jobs of {' and '.join(ONLY)}, with a group that starts with {PREFIX}")
    return out


def write(table):
    workflows = load()
    jobs, problems = pool(workflows)
    for workflow, names in jobs.items():
        known = table["jobs"].setdefault(workflow, {})
        problems += [f"{workflow}: no time for '{n}': give it one in runner-slots.json" for n in names if n not in known]
    if problems:
        return problems
    flat = [(w, n) for w in jobs for n in jobs[w]]
    work = [(table["jobs"][w][n]["minutes"], [s for s in SCENARIOS if runs_in(w, jobs[w][n][0], s)]) for w, n in flat]
    place = assign(work, table["slots"])
    table["jobs"] = {w: {} for w in jobs}
    for (w, n), (minutes, _), slot in zip(flat, work, place):
        table["jobs"][w][n] = {"minutes": minutes, "slot": f"{slot + 1:02d}"}
        if jobs[w][n][0] in ONLY[w]:
            table["jobs"][w][n]["only"] = ONLY[w][jobs[w][n][0]] or "no other job"
    body = ",\n".join(
        f'    "{w}": {{\n' + ",\n".join(f"      {json.dumps(n)}: {json.dumps(j)}" for n, j in names.items()) + "\n    }" for w, names in table["jobs"].items()
    )
    with open(TABLE, "w", encoding="utf-8") as out:
        out.write(f'{{\n  "slots": {table["slots"]},\n  "jobs": {{\n{body}\n  }}\n}}\n')
    for (workflow, job_id), line in groups(jobs, table).items():
        path = os.path.join(WORKFLOWS, workflow)
        text = open(path, encoding="utf-8").read()
        pattern = re.compile(rf"(\n  {re.escape(job_id)}:\n(?:(?!  \S).*\n)*?    concurrency:\n      group: ).*\n")
        text, found = pattern.subn(lambda m: m[1] + line + "\n", text, count=1)
        if found != 1:
            return [f"{workflow}: no `group:` line found for {job_id}"]
        with open(path, "w", encoding="utf-8") as out:
            out.write(text)
    return []


def measured():
    """{workflow: {name: median minutes}} over the newest successful runs of each kind."""
    repo = os.environ.get("REPO") or "{owner}/{repo}"

    def api(path, jq, *more):
        return subprocess.run(["gh", "api", f"repos/{repo}/actions/{path}", "--jq", jq, *more], check=True, capture_output=True, text=True).stdout

    out = {}
    for workflow in ONLY:
        times = {}
        for event, count in (("pull_request", 5), ("push", 3), ("schedule", 1)):
            runs = api(f"workflows/{workflow}/runs?event={event}&status=success&per_page={count}", ".workflow_runs[].id").split()
            for run in runs:
                wanted = '.jobs[] | select(.conclusion == "success") | [.name, (.completed_at | fromdate) - (.started_at | fromdate)] | @json'
                for line in api(f"runs/{run}/jobs?per_page=100", wanted, "--paginate").splitlines():
                    name, seconds = json.loads(line)
                    # The nightly runs without caches: its times count only for what nothing else runs.
                    times.setdefault(name, {}).setdefault(event == "schedule", []).append(seconds / 60)
        out[workflow] = {n: round(statistics.median(t.get(False) or t[True]), 1) for n, t in times.items()}
    return out


def report(table, times):
    """The line for the log, and whether the slots no longer fit a pull request of both modules."""
    scenario = next(iter(SCENARIOS))
    planned, newest, missing = [], [], 0
    for workflow, names in table["jobs"].items():
        for name, job in names.items():
            if job.get("only", PULL_REQUEST) == PULL_REQUEST:
                missing += name not in times[workflow]
                planned.append((job["minutes"], [scenario], job["slot"]))
                newest.append((times[workflow].get(name, job["minutes"]), [scenario], job["slot"]))
    was, was_best = walls(planned, table["slots"])[scenario]
    now, best = walls(newest, table["slots"])[scenario]
    line = f"{scenario}: fullest slot {now:.1f} min, best possible {best:.1f}; in runner-slots.json {was:.1f} and {was_best:.1f}; {missing} jobs without a new time"
    return line, now / best > DRIFT * was / was_best


def selftest():
    job = lambda name, rows=None: {"name": name, "concurrency": {"group": PREFIX + "01"}, **({"strategy": {"matrix": rows}} if rows else {})}
    shards = {"include": [{"shard": 1}, {"shard": 2}]}
    flows = {"dart-ci.yaml": {"jobs": {"t": job("t (${{ matrix.shard }})", shards), "q": job("q"), "x": {"runs-on": "u"}}}, "flutter-ci.yaml": {"jobs": {"e": job("e (${{ matrix.leg }})", {"leg": ["a b"]})}}}
    table = lambda *slots, minutes=5: {"slots": 4, "jobs": {"dart-ci.yaml": {n: {"minutes": minutes, "slot": s} for n, s in zip(("t (1)", "t (2)", "q"), slots)}, "flutter-ci.yaml": {"e (a b)": {"minutes": minutes, "slot": slots[3]}}}}

    def applied(t):
        for (w, j), g in groups(pool(flows)[0], t).items():
            flows[w]["jobs"][j]["concurrency"] = {"group": g}
        return check(flows, t)[0]

    good = table("01", "02", "03", "04")
    work = [(m, ["a pull request, both modules"]) for m in (6, 5, 4, 3, 2, 1)]
    place = assign(work, 3)
    cases = [
        ("each on a slot", applied(good) == []),
        ("the group of a matrix", groups(pool(flows)[0], good)[("dart-ci.yaml", "t")] == "rb-ci-${{ fromJSON('{\"1\":\"01\",\"2\":\"02\"}')[format('{0}', matrix.shard)] }}"),
        ("two on one slot", any("not balanced" in p for p in applied(table("01", "01", "03", "04")))),
        ("a slot that is not there", any("slot 05 of 4" in p for p in applied(table("01", "02", "03", "05")))),
        ("a workflow that was not written", applied(good) == [] and any("is not the one" in p for p in check(flows, table("02", "01", "03", "04"))[0])),
        ("a job without a time", any("no time for 'q'" in p for p in check(flows, {"slots": 4, "jobs": {**good["jobs"], "dart-ci.yaml": {k: v for k, v in good["jobs"]["dart-ci.yaml"].items() if k != "q"}}})[0])),
        ("a time without a job", any("no job on a slot" in p for p in check(flows, {"slots": 4, "jobs": {**good["jobs"], "flutter-ci.yaml": {**good["jobs"]["flutter-ci.yaml"], "z": {"minutes": 1, "slot": "01"}}}})[0])),
        ("longest with shortest", sorted(sum(work[i][0] for i in range(6) if place[i] == s) for s in range(3)) == [7, 7, 7]),
        ("times that did not move", not report(good, {w: {n: 5 for n in ns} for w, ns in good["jobs"].items()})[1]),
        ("a job that grew", report(good, {"dart-ci.yaml": {"q": 25}, "flutter-ci.yaml": {}})[1] is False),
        ("jobs that grew on one slot", report({"slots": 2, "jobs": {"dart-ci.yaml": {n: {"minutes": 5, "slot": s} for n, s in (("a", "01"), ("b", "01"), ("c", "02"), ("d", "02"))}, "flutter-ci.yaml": {}}}, {"dart-ci.yaml": {"a": 12, "b": 12}, "flutter-ci.yaml": {}})[1]),
    ]
    gates = lambda *jobs: gate_problems({w: {"jobs": {j: {"concurrency": {"group": g}} for x, j, g in jobs if x == w}} for w, _, _ in jobs})
    cases += [
        ("gates of their own", gates(("dart-release.yaml", "gate", "a"), ("flutter-release.yaml", "gate", "b"), ("x.yaml", "y", "c")) == []),
        ("two gates in one group", gates(("dart-release.yaml", "gate", "a"), ("flutter-release.yaml", "gate", "a")) != []),
        ("the same gate before the tag", gates(("dart-release.yaml", "gate", "a"), ("dart-tag.yaml", "proof", "a")) == []),
        ("the proof of the other module", gates(("dart-release.yaml", "gate", "a"), ("flutter-tag.yaml", "proof", "a")) != []),
        ("a job in the group of a gate", gates(("dart-release.yaml", "gate", "a"), ("x.yaml", "y", "a")) != []),
    ]
    foreign = lambda w, group, where="jobs": foreign_problems({w: {"jobs": {"j": {"concurrency": {"group": group}}}} if where == "jobs" else {"concurrency": {"group": group}, "jobs": {}}})
    cases += [
        ("a job of CI on a slot", foreign("dart-ci.yaml", "rb-ci-01") == []),
        ("a job elsewhere in its own group", foreign("dart-full.yaml", "rb-full-1") == []),
        ("a job elsewhere on a slot", foreign("dart-full.yaml", "rb-ci-01") != []),
        ("in other letters", foreign("dart-full.yaml", "RB-CI-01") != []),
        ("in one branch of an expression", foreign("dart-full.yaml", "${{ matrix.x && 'rb-ci-01' || 'x' }}") != []),
        ("the same in CI", foreign("dart-ci.yaml", "${{ matrix.x && 'rb-ci-01' || 'x' }}") != []),
        ("a whole workflow on a slot", foreign("dart-full.yaml", "rb-ci-01", "workflow") != []),
    ]
    return [name for name, passed in cases if not passed]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    for mode in ("write", "measure", "report"):
        parser.add_argument(f"--{mode}", action="store_true")
    args = parser.parse_args()
    table = json.load(open(TABLE, encoding="utf-8"))
    if args.report:
        line, moved = report(table, measured())
        print(line)
        if moved:
            print(f"::notice title=CI slots::The jobs no longer fit their slots: {line}. Run .github/runner_slots.py --measure.")
        return 0
    if args.measure:
        times = measured()
        for workflow, names in pool(load())[0].items():
            known = table["jobs"].setdefault(workflow, {})
            for name in names:
                if name in times[workflow]:
                    known[name] = {"minutes": times[workflow][name], "slot": known.get(name, {}).get("slot", "01")}
    if args.write or args.measure:
        problems = write(table)
        if problems:
            print("\n".join("FAIL " + p for p in problems))
            return 1
        table = json.load(open(TABLE, encoding="utf-8"))
    problems = [f"selftest: {name}" for name in selftest()]
    found, lines = check(load(), table)
    every = load(sorted(f for f in os.listdir(WORKFLOWS) if f.endswith((".yaml", ".yml"))))
    found += gate_problems(every) + foreign_problems(every)
    print("\n".join(lines + ["FAIL " + p for p in problems + found]))
    if problems or found:
        print("To fix it: python3 .github/runner_slots.py --write")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
