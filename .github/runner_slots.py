#!/usr/bin/env python3
"""Gives the jobs of Dart CI and Flutter CI their slots when a run starts.

  runner_slots.py --plan FILE  in the job `changes` of a run of FILE: which job takes which slot, for $GITHUB_OUTPUT
  runner_slots.py              check (pre-commit, in Dart CI): the workflows agree with runner-slots.json
  runner_slots.py --write      write the group of every job on a slot into the workflows
  runner_slots.py --measure    take the minutes from the newest successful runs (gh, about 25 API calls) into the table
  runner_slots.py --report     a notice for each job whose newest time is far from the table's
  runner_slots.py --idle       the slots of CI that nothing uses now, for background work (REPO=owner/name; 1 or 2 API calls)

A slot is a concurrency group: one job at a time, the next ones wait without a runner, also those of other runs. CI owns
the slots `rb-ci-NN` and takes no other group, even an idle one: a release job or another workflow never waits behind a job
of CI, and a re-run of a job, which keeps the plan of its first attempt, joins a slot of CI and nothing else.

HOW THE CAP HOLDS, at every moment. A job's group is an entry of a list that stands in the workflow; the plan only says
which. So whatever the plan answers, or when it dies, the group is one of that list, runner-budget.sh counts the list
against the cap, and GitHub runs one job of a group at a time. Two plans that choose the same slot make a queue, never
one more runner. That does not need the plans to know of each other; they do so only to spread the jobs well: the jobs
`changes` run one at a time (their group), so a plan nearly always sees what the one before it chose.

WORKFLOWS OF A BRANCH hold the cap only when each of their jobs takes a group that runner-budget.sh counts on main, with
`queue: max`. The plan asks GitHub which groups are in use, not the files of main, so it sees them. Background work that may
wait asks --idle first and starts one job of at most 15 minutes in each slot that it names, never a second one behind it.
Then CI goes around those slots, and when all are full it waits for one short job.

The plan takes the longest job first, each on the slot with the fewest minutes before it. It reads what runs and waits
with 5 to 15 API calls; without an answer it spreads the jobs evenly, starting at another slot for every run.

After a split, a new job or a new part: name it with its minutes in runner-slots.json (a guess will do), then --write.
--plan and --report need only Python and gh, the others PyYAML.
"""
import argparse
import concurrent.futures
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
UNKNOWN = 10  # minutes of a slot that is in use by a job the plan knows nothing of
RUNS = 10  # so many other runs a plan looks into, the oldest first
CALLS = 200  # API calls that a plan leaves to the other jobs: the token of all runs together has 1,000 an hour
KEYS = ("leg", "part", "shard", "name")  # the matrix value that tells the jobs of a matrix apart
FILES = ("dart-ci.yaml", "flutter-ci.yaml")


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


def slot_names(table):
    return [f"{PREFIX}{i:02d}" for i in range(1, table["own"] + 1)]


def group(job_id, key, table):
    """The concurrency group of a job: the entry of the list that the plan names, the first one when it names none."""
    names = json.dumps([name.removeprefix("rb-") for name in slot_names(table)], separators=(",", ":"))
    value = f"format('{{0}}', matrix.{key})" if key else "''"
    return f"rb-${{{{ fromJSON('{names}')[fromJSON(needs.changes.outputs.slots || '{{}}')['{job_id}'][{value}]] || 'ci-01' }}}}"


def pool(workflows):
    """The jobs on slots: {workflow: {name: (job id, matrix key, matrix value)}}, and what is wrong with them."""
    jobs, problems = {}, []
    for workflow in FILES:
        jobs[workflow] = {}
        for job_id, job in workflows[workflow]["jobs"].items():
            concurrency = job.get("concurrency")
            name = str(concurrency.get("group", "")) if isinstance(concurrency, dict) else ""
            if not (name.startswith(PREFIX) or "outputs.slots" in name):
                continue
            rows = entries(job)
            key = key_of(rows) if rows and rows != [{}] else None
            if rows is None or (key is None and rows != [{}]):
                problems.append(f"{workflow}: {job_id}: no matrix value of {', '.join(KEYS)} tells its jobs apart")
                continue
            needs = job.get("needs") or []
            if "changes" not in ([needs] if isinstance(needs, str) else needs):
                problems.append(f"{workflow}: {job_id}: a job on a slot needs the job `changes`, which plans the slots")
            for row in rows:
                jobs[workflow][title(job_id, job, row)] = (job_id, key, str(row[key]) if key else "")
    return jobs, problems


def check(workflows, table):
    jobs, problems = pool(workflows)
    if sorted(table) != ["jobs", "own"]:
        problems.append(f"runner-slots.json has {sorted(set(table) - {'jobs', 'own'})}: CI takes only its own slots")
    for workflow, names in jobs.items():
        known = table["jobs"].get(workflow, {})
        problems += [f"{workflow}: no minutes for '{n}' in runner-slots.json" for n in names if n not in known]
        problems += [f"{workflow}: runner-slots.json has '{n}', which is no job on a slot" for n in known if n not in names]
        problems += [f"{workflow}: runner-slots.json has another job id or matrix value for '{n}'" for n in names if n in known and [known[n]["job"], known[n]["value"]] != [names[n][0], names[n][2]]]
        for job_id, key in {(job_id, key) for job_id, key, _ in names.values()}:
            if workflows[workflow]["jobs"][job_id]["concurrency"] != {"group": group(job_id, key, table), "queue": "max"}:
                problems.append(f"{workflow}: the group of {job_id} is not the one that --write writes")
    return problems


def load(names=FILES):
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


GATED = ("dart-ci.yaml", "flutter-ci.yaml", "dart-full.yaml", "flutter-full.yaml")  # the runs a release gate waits for
OUTSIDE = ("issues", "issue_comment", "pull_request", "pull_request_target", "discussion", "discussion_comment", "fork", "watch")
BACKGROUND = ("schedule", "workflow_run")
CALLER = re.compile(r"\$\{\{ startsWith\(github\.workflow, '([^']+)'\) && '([^']+)' \|\| '([^']+)' \}\}")
TAG = re.compile(r"\$\{\{ github\.ref_type == 'tag' && '([^']+)' \|\| '([^']+)' \}\}")


def outside_problems(workflows):
    """A release gate waits for its runs at most 350 minutes. So no group that a job of those runs takes may also take a job
    that anyone can start (an issue, a pull request: the agent workflows, the commit message checks), a long agent run or
    background work (a schedule, a workflow_run, a group that a job takes only when not on a tag): filling that group would
    hold the release. CI's own jobs on pull requests are the exception: they are those runs, on the slots of CI."""
    def triggers(content):
        on = content.get("on", content.get(True)) or {}
        return set([on] if isinstance(on, str) else on)

    def values(group, caller, tag):
        group = str(group)
        found = CALLER.fullmatch(group)
        if found:  # the group of a reusable workflow that tells its callers apart by name
            return {found[2] if caller.startswith(found[1]) else found[3]}
        found = TAG.fullmatch(group)
        if found:  # a job that takes a group of its own in a run on a tag
            return {found[1] if tag else found[2]}
        if "${{" not in group:
            return {group}
        return {f"rb-{v}" for v in re.findall(r'"(ci-\d+)"', group)} | set(re.findall(r"'(rb-[\w-]+)'", group)) | {group}

    called = {}
    for workflow, content in workflows.items():
        for job in (content.get("jobs") or {}).values():
            uses = str(job.get("uses", ""))
            if uses.startswith("./.github/workflows/"):
                called.setdefault(uses.rsplit("/", 1)[1], []).append(workflow)
    gated, outside = {}, {}
    for workflow, content in workflows.items():
        for caller in called.get(workflow, [workflow]):
            name = str(workflows.get(caller, {}).get("name", caller))
            on = triggers(workflows.get(caller, {}))
            for job_id, job in (content.get("jobs") or {}).items():
                concurrency = job.get("concurrency")
                group = concurrency.get("group") if isinstance(concurrency, dict) else concurrency
                if group is None:
                    continue
                if caller in GATED:
                    for value in values(group, name, True):
                        gated.setdefault(value, []).append(f"{workflow}#{job_id}")
                    if TAG.fullmatch(str(group)):
                        for value in values(group, name, False):
                            outside.setdefault(value, []).append(f"{workflow}#{job_id} (not on a tag)")
                elif caller.startswith("agent-") or on & set(OUTSIDE + BACKGROUND):
                    for value in values(group, name, False):
                        outside.setdefault(value, []).append(f"{workflow}#{job_id}")
    return [f"the group {v} takes {', '.join(sorted(set(gated[v])))}, which a release gate waits for, and {', '.join(sorted(set(outside[v])))}, which anyone can start or which is background work: give these a group of their own"
            for v in sorted(set(gated) & set(outside))]


def foreign_problems(workflows):
    """A job on a slot that the table does not know would make jobs wait that no plan counts."""
    known = {(w, job_id) for w, names in pool({w: workflows.get(w, {"jobs": {}}) for w in FILES})[0].items() for job_id, _, _ in names.values()}
    out = []
    for workflow, content in workflows.items():
        for job_id, job in [("the workflow itself", content), *(content.get("jobs") or {}).items()]:
            # GitHub does not tell the case of a group's letters apart.
            if PREFIX in json.dumps(job.get("concurrency")).lower() and (workflow, job_id) not in known:
                out.append(f"{workflow}: {job_id}: the {PREFIX} groups are only for the jobs of {' and '.join(FILES)} that the plan knows")
    return out


def write(table):
    workflows = load()
    jobs, problems = pool(workflows)
    for workflow, names in jobs.items():
        known = table["jobs"].get(workflow, {})
        problems += [f"{workflow}: no minutes for '{n}': name it in runner-slots.json" for n in names if n not in known]
        table["jobs"][workflow] = {n: {**known.get(n, {"minutes": 5}), "job": job_id, "value": value} for n, (job_id, _, value) in names.items()}
    if problems:
        return problems
    save(table)
    for workflow, names in jobs.items():
        path = os.path.join(WORKFLOWS, workflow)
        text = open(path, encoding="utf-8").read()
        for job_id, key in {(job_id, key): 0 for job_id, key, _ in names.values()}:
            pattern = re.compile(rf"(\n  {re.escape(job_id)}:\n(?:(?!  \S).*\n)*?    concurrency:\n      group: ).*\n")
            text, found = pattern.subn(lambda m: m[1] + group(job_id, key, table) + "\n", text, count=1)
            if found != 1:
                return [f"{workflow}: no `group:` line found for {job_id}"]
        with open(path, "w", encoding="utf-8") as out:
            out.write(text)
    return []


def save(table):
    body = ",\n".join(
        f'    "{w}": {{\n' + ",\n".join(f"      {json.dumps(n)}: {json.dumps(j)}" for n, j in names.items()) + "\n    }" for w, names in table["jobs"].items()
    )
    with open(TABLE, "w", encoding="utf-8") as out:
        out.write(f'{{\n  "own": {table["own"]},\n  "jobs": {{\n{body}\n  }}\n}}\n')


def assign(work, loads, start):
    """{name: slot} for work = [(name, minutes)], the first ones first, each on the slot with the least before it.
    `loads`: {slot: minutes before a new job}. `start` breaks ties, so that runs do not all begin at the same slot."""
    slots = sorted(loads)
    turn = {slot: (i - start) % len(slots) for i, slot in enumerate(slots)}
    loads, out = dict(loads), {}
    for name, minutes in work:
        out[name] = min(loads, key=lambda slot: (loads[slot], turn[slot]))
        loads[out[name]] += minutes + GAP
    return out


def in_use(api):
    """The names of all groups of the repository with a job that runs or waits."""
    groups = api("concurrency_groups?per_page=100")
    names = [g["group_name"] for g in groups["concurrency_groups"]]
    for page in range(2, (groups["total_count"] + 99) // 100 + 1):
        names += [g["group_name"] for g in api(f"concurrency_groups?per_page=100&page={page}")["concurrency_groups"]]
    return names


def occupied(api, table, own_run):
    """{group: minutes of the jobs in it} of every group that is in use in the repository."""
    names = in_use(api)
    minutes = {n: j["minutes"] for jobs in table["jobs"].values() for n, j in jobs.items()}
    runs = [r["id"] for w in FILES for r in api(f"workflows/{w}/runs?per_page=30")["workflow_runs"] if r["status"] != "completed" and r["id"] != own_run]
    runs = sorted(runs)[:RUNS]
    loads = {}
    with concurrent.futures.ThreadPoolExecutor(8) as threads:
        for run in threads.map(lambda run: api(f"runs/{run}/concurrency_groups?per_page=100"), runs):
            for g in run["concurrency_groups"]:
                for member in g["group_members"]:
                    left = minutes.get(member.get("job_name"), UNKNOWN)
                    # How long a running job has been at it is not in the answer: half of it is left, on average.
                    loads[g["group_name"]] = loads.get(g["group_name"], 0) + (left / 2 if member["status"] == "in_progress" else left)
    return {name: loads.get(name, UNKNOWN) for name in names}


def plan(workflow, event, table, run, occupancy):
    """The slots of a run as {job id: {matrix value: index in slot_names}}. `occupancy`: occupied(), None without an answer."""
    names = slot_names(table)
    busy = occupancy or {}
    jobs = table["jobs"][workflow]
    kind = event if event in ("push", "pull_request") else "nightly"
    # The jobs that this kind of run has come first, then the longest.
    work = sorted(jobs, key=lambda n: (jobs[n].get("only", kind) != kind, -jobs[n]["minutes"]))
    chosen = assign([(n, jobs[n]["minutes"]) for n in work], {n: busy.get(n, 0) for n in names}, run)
    out = {}
    for name, slot in chosen.items():
        out.setdefault(jobs[name]["job"], {})[jobs[name]["value"]] = names.index(slot)
    return out


def gh_api(path):
    done = subprocess.run(["gh", "api", f"repos/{os.environ['REPO']}/actions/{path}"], check=True, capture_output=True, text=True, timeout=20)
    return json.loads(done.stdout)


def plan_run(workflow, table):
    run = int(os.environ["GITHUB_RUN_ID"])
    try:
        left = json.loads(subprocess.run(["gh", "api", "rate_limit"], check=True, capture_output=True, text=True, timeout=20).stdout)
        if left["resources"]["core"]["remaining"] < CALLS:
            raise ValueError("few API calls are left")
        occupancy = occupied(gh_api, table, run)
    except (subprocess.SubprocessError, OSError, ValueError, KeyError, TypeError) as error:
        print(f"::notice title=CI slots::GitHub did not say which slots are in use ({str(error)[:200]}); the jobs are spread evenly.", file=sys.stderr)
        occupancy = None
    slots = plan(workflow, os.environ["GITHUB_EVENT_NAME"], table, run, occupancy)
    names = slot_names(table)
    count = {}
    for values in slots.values():
        for index in values.values():
            count[names[index]] = count.get(names[index], 0) + 1
    print(f"in use: {json.dumps(occupancy)}", file=sys.stderr)
    print(f"jobs per slot: {json.dumps(count)}", file=sys.stderr)
    print("slots=" + json.dumps(slots, separators=(",", ":")))


def measured():
    """{workflow: {name: median minutes}} over the newest successful runs of each kind."""
    repo = os.environ.get("REPO") or "{owner}/{repo}"

    def api(path, jq, *more):
        return subprocess.run(["gh", "api", f"repos/{repo}/actions/{path}", "--jq", jq, *more], check=True, capture_output=True, text=True).stdout

    out = {}
    for workflow in FILES:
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
    """The jobs whose newest time is far from the table's."""
    out = []
    for workflow, names in table["jobs"].items():
        for name, job in names.items():
            now = times[workflow].get(name, job["minutes"])
            if abs(now - job["minutes"]) > max(3, job["minutes"] / 2):
                out.append(f"{workflow}: {name} takes {now} min, runner-slots.json says {job['minutes']}")
    return out


def selftest():
    shards = {"include": [{"shard": 1}, {"shard": 2}]}
    table = {"own": 3, "jobs": {
        "dart-ci.yaml": {"t (1)": {"minutes": 9, "job": "t", "value": "1"}, "t (2)": {"minutes": 4, "job": "t", "value": "2"}, "q": {"minutes": 3, "job": "q", "value": ""}, "night": {"minutes": 20, "only": "nightly", "job": "night", "value": ""}},
        "flutter-ci.yaml": {"e (a b)": {"minutes": 5, "job": "e", "value": "a b"}}}}
    job = lambda job_id, key, name, rows=None: {"name": name, "needs": "changes", "concurrency": {"group": group(job_id, key, table), "queue": "max"}, **({"strategy": {"matrix": rows}} if rows else {})}
    flows = lambda: {
        "dart-ci.yaml": {"jobs": {"t": job("t", "shard", "t (${{ matrix.shard }})", shards), "q": job("q", None, "q"), "night": job("night", None, "night"), "x": {"runs-on": "u"}}},
        "flutter-ci.yaml": {"jobs": {"e": job("e", "leg", "e (${{ matrix.leg }})", {"leg": ["a b"]})}}}

    def broken(change):
        w, t = flows(), json.loads(json.dumps(table))
        change(w["dart-ci.yaml"]["jobs"], t["jobs"]["dart-ci.yaml"])
        return check(w, t)

    def api(answers):
        def get(path):
            if path not in answers:
                raise KeyError(path)
            return answers[path]
        return get

    member = lambda name, status="pending": {"job_name": name, "status": status}
    answers = {
        "concurrency_groups?per_page=100": {"total_count": 101, "concurrency_groups": [{"group_name": "rb-ci-01"}, {"group_name": "rb-ci-02"}]},
        "concurrency_groups?per_page=100&page=2": {"concurrency_groups": [{"group_name": "rb-full-1"}]},
        "workflows/dart-ci.yaml/runs?per_page=30": {"workflow_runs": [{"id": 1, "status": "in_progress"}, {"id": 2, "status": "completed"}, {"id": 9, "status": "in_progress"}]},
        "workflows/flutter-ci.yaml/runs?per_page=30": {"workflow_runs": [{"id": 3, "status": "pending"}]},
        "runs/1/concurrency_groups?per_page=100": {"concurrency_groups": [{"group_name": "rb-ci-01", "group_members": [member("t (2)", "in_progress"), member("q")]}]},
        "runs/3/concurrency_groups?per_page=100": {"concurrency_groups": [{"group_name": "rb-ci-01", "group_members": [member("e (a b)")]}]},
    }
    pull = lambda occupancy, run=0: plan("dart-ci.yaml", "pull_request", table, run, occupancy)
    foreign = lambda w, name, where="jobs": foreign_problems({w: {"jobs": {"j": {"concurrency": {"group": name}}}} if where == "jobs" else {"concurrency": {"group": name}, "jobs": {}}})
    gates = lambda *jobs: gate_problems({w: {"jobs": {j: {"concurrency": {"group": g}} for x, j, g in jobs if x == w}} for w, _, _ in jobs})
    route = {"jobs": {"r": {"concurrency": {"group": "${{ startsWith(github.workflow, 'Agent') && 'rb-agent' || 'rb-tiny' }}"}}}}
    call = {"jobs": {"route": {"uses": "./.github/workflows/route.yaml"}}}
    side = lambda **more: outside_problems({"dart-full.yaml": {"jobs": {"cov": {"concurrency": {"group": "rb-full"}}, **call["jobs"]}}, "route.yaml": route, **more})
    cases = [
        ("as written", check(flows(), table) == []),
        ("the group", group("q", None, table) == "rb-${{ fromJSON('[\"ci-01\",\"ci-02\",\"ci-03\"]')[fromJSON(needs.changes.outputs.slots || '{}')['q']['']] || 'ci-01' }}"),
        ("a job without minutes", any("no minutes for 'q'" in p for p in broken(lambda w, t: t.pop("q")))),
        ("minutes without a job", any("no job on a slot" in p for p in broken(lambda w, t: w.pop("q")))),
        ("another group", any("the group of q" in p for p in broken(lambda w, t: w["q"]["concurrency"].update(group="rb-ci-01")))),
        ("the group of another job", any("the group of q" in p for p in broken(lambda w, t: w["q"]["concurrency"].update(group=group("t", None, table))))),
        ("no queue", any("the group of q" in p for p in broken(lambda w, t: w["q"]["concurrency"].pop("queue")))),
        ("a job that does not wait for the plan", any("needs the job" in p for p in broken(lambda w, t: w["q"].pop("needs")))),
        ("another matrix value", any("another job id" in p for p in broken(lambda w, t: t["t (1)"].update(value="3")))),
        ("what is in use", occupied(api(answers), table, 9) == {"rb-ci-01": 10, "rb-ci-02": UNKNOWN, "rb-full-1": UNKNOWN}),
        ("the longest first, each on the slot with the least before it", pull({}) == {"t": {"1": 0, "2": 1}, "q": {"": 2}, "night": {"": 2}}),
        ("an idle group of another workflow is not taken", pull({"rb-full-1": 0}) == pull({})),
        ("a table that borrows a group", any("only its own slots" in p for p in check(flows(), {**table, "borrowed": ["rb-full-1"]}))),
        ("not behind another run", pull({"rb-ci-01": 30, "rb-full-1": 1})["t"] == {"1": 1, "2": 2}),
        ("the nightly's longest first", plan("dart-ci.yaml", "schedule", table, 0, {"rb-full-1": 1})["night"] == {"": 0}),
        ("every slot that a plan can name is in the list", all(0 <= i < 3 for o in (None, {}, {"rb-full-1": 1}, {"rb-ci-02": 99}) for run in range(5) for v in pull(o, run).values() for i in v.values())),
        ("no answer: spread evenly", {i for v in pull(None).values() for i in v.values()} == {0, 1, 2}),
        ("no answer: each run at another slot", pull(None, 1)["t"]["1"] == 1),
        ("a time that moved", report(table, {"dart-ci.yaml": {"t (1)": 14, "q": 5}, "flutter-ci.yaml": {}}) == ["dart-ci.yaml: t (1) takes 14 min, runner-slots.json says 9"]),
        ("nothing anyone starts shares a group with a gated run", side(**{"agent-run.yaml": {"name": "Agent run", "jobs": {"a": {"concurrency": {"group": "rb-agent"}}, **call["jobs"]}}}) == []),
        ("an agent run in the group of Full", side(**{"agent-run.yaml": {"name": "Agent run", "jobs": {"a": {"concurrency": {"group": "rb-full"}}}}}) != []),
        ("a check of every pull request in the group of Full", side(**{"pr.yaml": {"on": {"pull_request": {}}, "jobs": {"c": {"concurrency": {"group": "rb-full"}}}}}) != []),
        ("a reusable workflow that gives an agent run the slot of Full", outside_problems({"dart-full.yaml": {"jobs": {"cov": {"concurrency": {"group": "rb-tiny"}}}}, "route.yaml": {"jobs": {"r": {"concurrency": {"group": "rb-tiny"}}}}, "agent-run.yaml": {"name": "Agent run", "jobs": call["jobs"]}}) != []),
        ("a run on a tag takes a group of its own", outside_problems({"dart-full.yaml": {"jobs": {"cov": {"concurrency": {"group": "${{ github.ref_type == 'tag' && 'rb-rel' || 'rb-full' }}"}}}}, "n.yaml": {"on": {"schedule": []}, "jobs": {"n": {"concurrency": {"group": "rb-full"}}}}}) == []),
        ("a run on a tag in the group of background work", outside_problems({"dart-full.yaml": {"jobs": {"cov": {"concurrency": {"group": "rb-full"}}}}, "n.yaml": {"on": {"schedule": []}, "jobs": {"n": {"concurrency": {"group": "rb-full"}}}}}) != []),
        ("a tag's group that other runs of Full take too", outside_problems({"dart-full.yaml": {"jobs": {"cov": {"concurrency": {"group": "${{ github.ref_type == 'tag' && 'rb-rel' || 'rb-full' }}"}}, "s": {"concurrency": {"group": "${{ github.ref_type == 'tag' && 'rb-full' || 'rb-rel' }}"}}}}}) != []),
        ("a push-only workflow may share", side(**{"cache.yaml": {"on": {"push": {}}, "jobs": {"c": {"concurrency": {"group": "rb-full"}}}}}) == []),
        ("gates of their own", gates(("dart-release.yaml", "gate", "a"), ("flutter-release.yaml", "gate", "b"), ("x.yaml", "y", "c")) == []),
        ("two gates in one group", gates(("dart-release.yaml", "gate", "a"), ("flutter-release.yaml", "gate", "a")) != []),
        ("the same gate before the tag", gates(("dart-release.yaml", "gate", "a"), ("dart-tag.yaml", "proof", "a")) == []),
        ("the proof of the other module", gates(("dart-release.yaml", "gate", "a"), ("flutter-tag.yaml", "proof", "a")) != []),
        ("a job in the group of a gate", gates(("dart-release.yaml", "gate", "a"), ("x.yaml", "y", "a")) != []),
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
    parser.add_argument("--plan", choices=FILES)
    for mode in ("write", "measure", "report", "idle"):
        parser.add_argument(f"--{mode}", action="store_true")
    args = parser.parse_args()
    table = json.load(open(TABLE, encoding="utf-8"))
    if args.plan:
        plan_run(args.plan, table)
        return 0
    if args.idle:
        busy = {name.lower() for name in in_use(gh_api)}
        print("\n".join(name for name in slot_names(table) if name.startswith(PREFIX) and name not in busy))
        return 0
    if args.report:
        moved = report(table, measured())
        print("\n".join(moved) or "every job takes about the time in runner-slots.json")
        if moved:
            print(f"::notice title=CI slots::{len(moved)} jobs take another time than runner-slots.json says. Run .github/runner_slots.py --measure.")
        return 0
    if args.measure:
        for workflow, times in measured().items():
            for name, job in table["jobs"][workflow].items():
                job["minutes"] = times.get(name, job["minutes"])
        save(table)
    problems = write(table) if args.write else []
    every = load(sorted(f for f in os.listdir(WORKFLOWS) if f.endswith((".yaml", ".yml"))))
    problems += [f"selftest: {name}" for name in selftest()] + pool(every)[1] + check(every, table) + gate_problems(every) + outside_problems(every) + foreign_problems(every)
    print("\n".join("FAIL " + p for p in problems) or f"{sum(map(len, table['jobs'].values()))} jobs on {len(slot_names(table))} slots")
    if problems:
        print("To fix a group: python3 .github/runner_slots.py --write")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
