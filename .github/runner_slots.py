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
of CI.

RELEASE SLOTS, the last `release` of the `own` slots in runner-slots.json. The runs that a release gate takes as proof (a
nightly, a dispatch: PROOF) take only those, so they never wait behind the queue of pull requests. Other runs take the
other slots and borrow the release slots that GitHub says are empty: into each, one job of at most `lend.minutes`. Such a job has a timeout of
`lend.timeout` minutes when it is on a release slot (--write writes it), so a release waits at most that long for each
job lent to a slot; two plans at the same moment can lend the same empty slot. A re-run keeps the plan of its first
attempt, its slots and its timeouts.

HOW THE CAP HOLDS, at every moment. A job's group is an entry of a list that stands in the workflow; the plan only says
which. So whatever the plan answers, or when it dies, the group is one of that list, runner-budget.sh counts the list
against the cap, and GitHub runs one job of a group at a time. Two plans that choose the same slot make a queue, never
one more runner. That does not need the plans to know of each other; they do so only to spread the jobs well. The jobs
`changes` run in four groups (rb-tiny-changes), so plans run side by side, and GitHub shows a run's jobs in their groups
only a moment after its plan: each plan logs the minutes it puts on each slot (`planned:`), and a plan reads that line of
every run whose `changes` ended in the last RECENT seconds, so three plans in one minute take other slots.

WORKFLOWS OF A BRANCH hold the cap only when each of their jobs takes a group that runner-budget.sh counts on main, with
`queue: max`. The plan asks GitHub which groups are in use, not the files of main, so it sees them. Background work that may
wait asks --idle first and starts one job of at most 15 minutes in each slot that it names, never a second one behind it.
Then CI goes around those slots, and when all are full it waits for one short job.

The plan takes the longest job first, each on the slot with the fewest minutes before it. It reads what runs and waits
in every run that is not done (one API call each, one or two more for a young run with no job on a slot yet), and a
group that the repository's list of groups misses; without an answer it spreads the jobs evenly, starting at another
slot for every run.

UNLIMITED MODE ("unlimited": true in runner-slots.json; the owner's call of 2026-12-16, a burst of compute to drain the
merge queue): our own throttles are off and only GitHub's concurrency limit of the organization holds. --write appends
SUFFIX to the group of every job on a slot and of every other job in a throttle group (THROTTLE: the tiny, conclusion,
commit message, misc, full, perf, tools and Mac misc groups), so each job takes a group of its own, and then turns that
job's whole `concurrency:` block into comment lines that start with MARK: a group of a job's own holds nothing back, and
job-level groups appeared to slow down how fast GitHub starts jobs (2026-12-16). load() reads those lines as if they were
not comments, so the checks see the group --write would restore; --write with "unlimited": false takes MARK off. A plan then asks
GitHub nothing and names no slot, and a job keeps the timeout its author wrote. Unchanged: the release groups, and the
groups of jobs that may run on the self-hosted Mac or come from its routing (KEEP), so releases and that routing work as
before, and the reports that open issues (KEEP_JOBS), so two at once cannot open the same issue twice. To go back: "unlimited": false, then --write (or revert the change that set it).

After a split, a new job or a new part: name it with its minutes in runner-slots.json (a guess will do), then --write.
--plan and --report need only Python and gh, the others PyYAML.
"""
import argparse
import concurrent.futures
import datetime
import http.client
import json
import os
import re
import statistics
import subprocess
import sys
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
TABLE = os.path.join(HERE, "runner-slots.json")
WORKFLOWS = os.path.join(HERE, "workflows")
PREFIX = "rb-ci-"
PROOF = ("schedule", "workflow_dispatch")  # the runs that a release gate takes as proof: nightlies and dispatches
GAP = 0.25  # minutes until the next job of a slot has its runner
UNKNOWN = 10  # minutes of a slot that is in use by a job the plan knows nothing of
RUNS = 100  # so many other active runs a plan looks into, the oldest first (all of them, in practice)
RECENT = 150  # seconds: a run whose `changes` ended this recently counts by the plan it logged, which its groups may not show yet
YOUNG = 900  # seconds: only a run created this recently can have such a plan (its jobs are read to know)
READS = 4  # so many such runs a plan reads at most, the newest first: two API calls each
LOW_RUNS = 10  # the runs a plan looks into when the token has only 1,000 calls an hour
STATUSES = ("in_progress", "queued", "pending", "waiting")  # a run that is not done
CALLS = 200  # API calls that a plan leaves to the other jobs: the token of all runs together has 1,000 or 15,000 an hour
KEYS = ("leg", "part", "shard", "name")  # the matrix value that tells the jobs of a matrix apart
FILES = ("dart-ci.yaml", "flutter-ci.yaml")
# Unlimited mode: what --write appends to a throttle group, a group of each job's own (run, job id, matrix leg).
SUFFIX = "${{ format('-u{0}-{1}-{2}', github.run_id, github.job, strategy.job-index) }}"
# The groups that stay as they are in unlimited mode: the releases and their gates, and the jobs that may run on the
# self-hosted Mac or route to it (the agents, the macOS legs of Full and their fallback, the watcher of the Mac).
KEEP = re.compile(r"rb-(misc-release|release-gate|agent|mac-dart-full|mac-flutter-full|misc-mac-watch)")
# Jobs that keep their shared group in unlimited mode: they open or update issues, and two at once would open duplicates.
KEEP_JOBS = {("ci-main-red.yaml", "report"), ("flake-sweep-report.yaml", "report"), ("last-rc-report.yaml", "report")}
# Unlimited mode comments out each job-level `concurrency:` block whose group has SUFFIX, line by line, with this mark.
MARK = "#u|"


def unmarked(text):
    """The workflow text with the blocks that unlimited mode commented out back in place."""
    return re.sub(r"(?m)^" + re.escape(MARK), "", text)


def marked(text):
    """The workflow text with each job-level `concurrency:` block whose group ends with SUFFIX commented out (MARK)."""
    lines, out, i = text.split("\n"), [], 0
    while i < len(lines):
        if lines[i] == "    concurrency:":
            end = i + 1
            while end < len(lines) and lines[end].startswith("      "):
                end += 1
            if any(line.startswith("      group: ") and line.endswith(SUFFIX) for line in lines[i + 1:end]):
                out += [MARK + line for line in lines[i:end]]
                i = end
                continue
        out.append(lines[i])
        i += 1
    return "\n".join(out)


def collision_problems(workflows, free):
    """Job-level groups, as GitHub reads the files (MARK lines are comments), that make jobs wait on each other by mistake.

    `github.job` is empty in a job-level `concurrency:` (2026-12-16: every job of a run with the same job-index then
    shared one group, and they ran one at a time). In unlimited mode the only job-level groups of ours (rb-) left are
    the ones meant to be shared: KEEP and KEEP_JOBS."""
    problems = []
    for workflow, content in workflows.items():
        for job_id, job in ((content or {}).get("jobs") or {}).items():
            concurrency = job.get("concurrency")
            name = str(concurrency.get("group", "")) if isinstance(concurrency, dict) else str(concurrency or "")
            if "github.job" in name:
                problems.append(f"{workflow}: the group of {job_id} uses github.job, which is empty in a job-level concurrency: the jobs of a run would share it")
            if free and "rb-" in name and not KEEP.search(name) and (workflow, job_id) not in KEEP_JOBS:
                problems.append(f"{workflow}: {job_id} keeps a job-level group in unlimited mode ({name[:60]}): run --write")
    return problems


def raw_load(names=None):
    """The workflows as GitHub reads them: the lines unlimited mode commented out stay comments."""
    import yaml

    names = names if names is not None else sorted(f for f in os.listdir(WORKFLOWS) if f.endswith((".yaml", ".yml")))
    return {name: yaml.safe_load(open(os.path.join(WORKFLOWS, name), encoding="utf-8")) for name in names}


def mark_problems(table, names=None):
    """A workflow whose blocks are not as --write leaves them: commented out in unlimited mode, in place without it."""
    free, problems = bool(table.get("unlimited")), []
    for name in names if names is not None else sorted(f for f in os.listdir(WORKFLOWS) if f.endswith((".yaml", ".yml"))):
        text = open(os.path.join(WORKFLOWS, name), encoding="utf-8").read()
        if text != (marked(unmarked(text)) if free else unmarked(text)):
            problems.append(f"{name}: a job-level concurrency block is not as --write leaves it (unlimited {str(free).lower()}): run --write")
    return problems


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
    """The slots of CI, the release slots last: a plan names a slot by its index in this list."""
    return [f"{PREFIX}{i:02d}" for i in range(1, table["own"] + 1)]


def release_slots(table):
    return slot_names(table)[table["own"] - table.get("release", 0) :]


def matrix_value(key):
    return f"format('{{0}}', matrix.{key})" if key else "''"


def timeout(job_id, key, table, limit):
    """The timeout of a job on a slot: `lend.timeout` when a run that is no proof lent it a release slot, else `limit`."""
    index = f"fromJSON(needs.changes.outputs.slots || '{{}}')['{job_id}'][{matrix_value(key)}]"
    return (f"${{{{ github.event_name != 'schedule' && github.event_name != 'workflow_dispatch' && {index} >= {table['own'] - table['release']}"
            f" && {table['lend']['timeout']} || {limit} }}}}")


LENT = re.compile(r"\$\{\{ github\.event_name != 'schedule' && github\.event_name != 'workflow_dispatch' && fromJSON\(needs\.changes\.outputs\.slots \|\| '\{\}'\)\['[^']+'\]\[[^\]]*\] >= \d+ && (\d+) \|\| (.+) \}\}")


def original_text(limit):
    """The timeout as its author wrote it, in the form of the workflow file: a number, or a whole expression."""
    found = original(limit)
    return found if found.isdigit() or found == limit else f"${{{{ {found} }}}}"


def original(limit):
    """The timeout of a job as its author wrote it, from what is in the workflow now."""
    found = LENT.fullmatch(limit)
    if found:
        return found[2]
    found = re.fullmatch(r"\$\{\{ *(.+?) *\}\}", limit)
    return found[1] if found else limit


def group(job_id, key, table):
    """The concurrency group of a job: the entry of the list that the plan names, the first one when it names none."""
    names = json.dumps([name.removeprefix("rb-") for name in slot_names(table)], separators=(",", ":"))
    value = matrix_value(key)
    return f"rb-${{{{ fromJSON('{names}')[fromJSON(needs.changes.outputs.slots || '{{}}')['{job_id}'][{value}]] || 'ci-01' }}}}"


def throttled(workflows):
    """{workflow: [job id]}: the jobs outside the slots of CI whose group is a throttle of ours, as unlimited mode sees it."""
    out = {}
    for workflow, content in workflows.items():
        for job_id, job in ((content or {}).get("jobs") or {}).items():
            concurrency = job.get("concurrency")
            name = str(concurrency.get("group", "")) if isinstance(concurrency, dict) else ""
            if "rb-" not in name or KEEP.search(name) or (workflow, job_id) in KEEP_JOBS or name.startswith(PREFIX) or "outputs.slots" in name:
                continue
            out.setdefault(workflow, []).append(job_id)
    return out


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
    if not set(table) <= {"jobs", "own", "release", "lend", "unlimited"}:
        problems.append(f"runner-slots.json has {sorted(set(table) - {'jobs', 'own', 'release', 'lend', 'unlimited'})}: CI takes only its own slots")
    free = bool(table.get("unlimited"))
    lifted = throttled(workflows)
    for workflow, content in workflows.items():
        for job_id, job in ((content or {}).get("jobs") or {}).items():
            name = str(job["concurrency"].get("group", "")) if isinstance(job.get("concurrency"), dict) else ""
            if name.endswith(SUFFIX) and job_id not in lifted.get(workflow, []) and "outputs.slots" not in name:
                problems.append(f"{workflow}: {job_id} keeps its group in unlimited mode (KEEP), but it has the suffix: run --write")
    for workflow, ids in lifted.items():
        for job_id in ids:
            if str(workflows[workflow]["jobs"][job_id]["concurrency"]["group"]).endswith(SUFFIX) != free:
                problems.append(f"{workflow}: the group of {job_id} is not the one that --write writes (unlimited {str(free).lower()})")
    for workflow, names in jobs.items():
        known = table["jobs"].get(workflow, {})
        problems += [f"{workflow}: no minutes for '{n}' in runner-slots.json" for n in names if n not in known]
        problems += [f"{workflow}: runner-slots.json has '{n}', which is no job on a slot" for n in known if n not in names]
        problems += [f"{workflow}: runner-slots.json has another job id or matrix value for '{n}'" for n in names if n in known and [known[n]["job"], known[n]["value"]] != [names[n][0], names[n][2]]]
        for job_id, key in {(job_id, key) for job_id, key, _ in names.values()}:
            if workflows[workflow]["jobs"][job_id]["concurrency"] != {"group": group(job_id, key, table) + (SUFFIX if free else ""), "queue": "max"}:
                problems.append(f"{workflow}: the group of {job_id} is not the one that --write writes")
            limit = str(workflows[workflow]["jobs"][job_id].get("timeout-minutes", ""))
            if table.get("release") and limit != (original_text(limit) if free else timeout(job_id, key, table, original(limit))):
                problems.append(f"{workflow}: the timeout of {job_id} is not the one that --write writes (the cap on a release slot)")
    return problems


def load(names=FILES):
    import yaml

    return {name: yaml.safe_load(unmarked(open(os.path.join(WORKFLOWS, name), encoding="utf-8").read())) for name in names}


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
RELEASES = ("dart-release.yaml", "flutter-release.yaml")  # the release itself, after its gate
OUTSIDE = ("issues", "issue_comment", "pull_request", "pull_request_target", "discussion", "discussion_comment", "fork", "watch")
SHORT = 20  # minutes: a job that may share a group with the jobs of a release's proof runs ends within so many
CALLER = re.compile(r"\$\{\{ startsWith\(github\.workflow, '([^']+)'\) && '([^']+)' \|\| '([^']+)' \}\}")
PROOF_GROUP = re.compile(r"\$\{\{ \(github\.event_name == 'schedule' \|\| github\.event_name == 'workflow_dispatch'\) && '([^']+)' \|\| '([^']+)' \}\}")


def outside_problems(workflows, table=None):
    """A release gate waits for its proof runs (a nightly or a dispatch of CI and Full: PROOF) at most 350 minutes. So no
    group that a job of a proof run takes may also take a job that anyone can start (an issue, a pull request: the agent
    workflows, the commit message checks), or background work (whatever starts it) that may take longer than SHORT
    minutes by its timeout. The other runs of CI and Full themselves are the exception: on a release slot a job of theirs
    has the cap of a lent job (check), and a plan lends only an empty slot."""
    def triggers(content):
        on = content.get("on", content.get(True)) or {}
        return set([on] if isinstance(on, str) else on)

    def values(group, caller, proof):
        group = str(group)
        found = CALLER.fullmatch(group)
        if found:  # the group of a reusable workflow that tells its callers apart by name
            return {found[2] if caller.startswith(found[1]) else found[3]}
        found = PROOF_GROUP.fullmatch(group)
        if found:  # a job that takes a group of its own in a proof run
            return {found[1] if proof else found[2]}
        if "outputs.slots" in group:  # the slots of CI: a proof run takes the release slots, other runs any
            names = {f"rb-{v}" for v in re.findall(r'"(ci-\d+)"', group)}
            return set(release_slots(table)) & names if proof and table and table.get("release") else names
        if "${{" not in group:
            return {group}
        return set(re.findall(r"'(rb-[\w-]+)'", group)) | {group}

    def bound(job):
        limit = str(job.get("timeout-minutes", ""))
        found = LENT.fullmatch(limit)
        return int(found[1]) if found else int(limit) if limit.isdigit() else None

    called = {}
    for workflow, content in workflows.items():
        for job in (content.get("jobs") or {}).values():
            uses = str(job.get("uses", ""))
            if uses.startswith("./.github/workflows/"):
                called.setdefault(uses.rsplit("/", 1)[1], []).append(workflow)
    proof, others = {}, {}
    for workflow, content in workflows.items():
        for caller in called.get(workflow, [workflow]):
            name = str(workflows.get(caller, {}).get("name", caller))
            anyone = caller.startswith("agent-") or bool(triggers(workflows.get(caller, {})) & set(OUTSIDE))
            for job_id, job in (content.get("jobs") or {}).items():
                concurrency = job.get("concurrency")
                group = concurrency.get("group") if isinstance(concurrency, dict) else concurrency
                if group is None or str(group).endswith(SUFFIX):  # a group of the job's own shares with nothing
                    continue
                if caller in GATED:
                    for value in values(group, name, True):
                        proof.setdefault(value, set()).add(f"{workflow}#{job_id}")
                    continue
                if caller in RELEASES:
                    continue
                limit = bound(job)
                if anyone:
                    why = "anyone can start it"
                elif limit is None or limit > SHORT:
                    why = f"background work without a timeout of at most {SHORT} minutes"
                else:
                    continue
                for value in values(group, name, True) | values(group, name, False):
                    others.setdefault(value, set()).add(f"{workflow}#{job_id} ({why})")
    return [f"the group {v} takes {', '.join(sorted(proof[v]))} of a release's proof runs, and {', '.join(sorted(others[v]))}: give these a group of their own"
            for v in sorted(set(proof) & set(others))]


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
    every_file = sorted(f for f in os.listdir(WORKFLOWS) if f.endswith((".yaml", ".yml")))
    for name in every_file:  # the commented-out blocks back in place first; unlimited mode comments them out again below
        path = os.path.join(WORKFLOWS, name)
        text = open(path, encoding="utf-8").read()
        if unmarked(text) != text:
            with open(path, "w", encoding="utf-8") as out:
                out.write(unmarked(text))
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
            text, found = pattern.subn(lambda m: m[1] + group(job_id, key, table) + (SUFFIX if table.get("unlimited") else "") + "\n", text, count=1)
            if found != 1:
                return [f"{workflow}: no `group:` line found for {job_id}"]
            if table.get("release"):
                pattern = re.compile(rf"(\n  {re.escape(job_id)}:\n(?:(?!  \S).*\n)*?    timeout-minutes: )(.*)\n")
                write_limit = (lambda m: m[1] + original_text(m[2]) + "\n") if table.get("unlimited") else (lambda m: m[1] + timeout(job_id, key, table, original(m[2])) + "\n")
                text, found = pattern.subn(write_limit, text, count=1)
                if found != 1:
                    return [f"{workflow}: no `timeout-minutes:` line found for {job_id}"]
        with open(path, "w", encoding="utf-8") as out:
            out.write(text)
    every = load(sorted(f for f in os.listdir(WORKFLOWS) if f.endswith((".yaml", ".yml"))))
    lifted = throttled(every)
    # The throttle groups, and any other group that still carries the suffix (it loses it).
    stale = {w: [j for j, job in ((c or {}).get("jobs") or {}).items() if isinstance(job.get("concurrency"), dict)
                 and str(job["concurrency"].get("group", "")).endswith(SUFFIX) and j not in lifted.get(w, [])
                 and not (w in FILES and "outputs.slots" in str(job["concurrency"].get("group", "")))] for w, c in every.items()}
    for workflow in sorted(set(lifted) | {w for w, ids in stale.items() if ids}):
        path = os.path.join(WORKFLOWS, workflow)
        text = open(path, encoding="utf-8").read()
        for job_id in lifted.get(workflow, []) + stale.get(workflow, []):
            on = table.get("unlimited") and job_id in lifted.get(workflow, [])
            pattern = re.compile(rf"(\n  {re.escape(job_id)}:\n(?:(?!  \S).*\n)*?    concurrency:\n(?:      (?!group:).*\n)*?      group: )(.*)\n")
            def suffixed(m, on=on):
                return m[1] + m[2].removesuffix(SUFFIX) + (SUFFIX if on else "") + "\n"
            text, found = pattern.subn(suffixed, text, count=1)
            if found != 1:
                return [f"{workflow}: no `group:` line found for {job_id}"]
        with open(path, "w", encoding="utf-8") as out:
            out.write(text)
    if table.get("unlimited"):
        for name in every_file:
            path = os.path.join(WORKFLOWS, name)
            text = open(path, encoding="utf-8").read()
            if marked(text) != text:
                with open(path, "w", encoding="utf-8") as out:
                    out.write(marked(text))
    return []


def save(table):
    body = ",\n".join(
        f'    "{w}": {{\n' + ",\n".join(f"      {json.dumps(n)}: {json.dumps(j)}" for n, j in names.items()) + "\n    }" for w, names in table["jobs"].items()
    )
    with open(TABLE, "w", encoding="utf-8") as out:
        more = "".join(f'  "{key}": {json.dumps(table[key])},\n' for key in ("unlimited", "release", "lend") if key in table)
        out.write(f'{{\n  "own": {table["own"]},\n{more}  "jobs": {{\n{body}\n  }}\n}}\n')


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


def active_runs(api, own_run):
    """The runs of CI that are not done, but this one, the oldest first: every one, by status."""
    runs = {}
    for w in FILES:
        for status in STATUSES:
            for r in api(f"workflows/{w}/runs?status={status}&per_page=100")["workflow_runs"]:
                if r["id"] != own_run:
                    runs[r["id"]] = r
    return [runs[i] for i in sorted(runs)][:RUNS]


PLANNED = re.compile(r"^(?:\S+ )?planned: (\{[^\n]{0,4094}\})[ \t\r]*$", re.M)  # one line of at most 4 KB
LOG_BYTES = 1 << 20  # of a job's log, at most this much is read
TRUSTED = ("push", "merge_group", "schedule", "workflow_dispatch")  # events whose runs run main's workflow files


def trusted(run):
    """Whether a run's log can be believed: an event of this repository's own branches, or a pull request from a branch
    of this repository. A fork's run, or a run of another event, can print anything into its log."""
    if run.get("event") in TRUSTED:
        return True
    head, base = (run.get("head_repository") or {}).get("full_name"), (run.get("repository") or {}).get("full_name")
    return run.get("event") == "pull_request" and head is not None and head == base


def parse_planned(text, slots):
    """{slot: minutes} of one `planned:` line, None when it is anything else: only the slots in `slots`, each with a number
    from 0 to 360. Never raises, whatever the line holds (a log is the text of another run)."""
    try:
        value = json.loads(text)
        if not isinstance(value, dict) or not value:
            return None
        out = {}
        for slot, minutes in value.items():
            if slot not in slots or isinstance(minutes, bool) or not isinstance(minutes, (int, float)):
                return None
            minutes = float(minutes)
            if not (0 <= minutes <= 360):  # also NaN
                return None
            out[slot] = minutes
        return out
    except Exception:  # deep nesting (RecursionError), a huge number (OverflowError), anything: not a plan
        return None


def planned_of(api, log, run, now, slots):
    """{slot: minutes} that `run` planned for the jobs it starts, when its `changes` job ended within RECENT seconds, else None.
    `log(job_id)`: the text of a job's log. `slots`: the slots that a plan may name."""
    if not trusted(run):
        return None
    jobs = api(f"runs/{run['id']}/jobs?per_page=100")["jobs"]
    changes = [j for j in jobs if j["name"].lower().startswith("changes") and j.get("completed_at")]
    for job in changes:
        ended = datetime.datetime.fromisoformat(job["completed_at"].replace("Z", "+00:00"))
        if (now - ended).total_seconds() <= RECENT:
            found = PLANNED.findall((log(job["id"]) or "")[:LOG_BYTES])
            if found:
                return parse_planned(found[-1], slots)
    return None


def occupied(api, table, own_run, log=None, now=None, runs_cap=RUNS, reads=READS):
    """{group: minutes of the jobs in it} of every group that is in use in the repository.

    Every active run counts by the jobs in its groups. A run whose plan was made a moment ago counts by that plan as well
    (its `planned:` line, read from the log of its `changes` job): GitHub may not list its jobs in their groups yet."""
    names = in_use(api)
    minutes = {n: j["minutes"] for jobs in table["jobs"].values() for n, j in jobs.items()}
    now = now or datetime.datetime.now(datetime.timezone.utc)
    runs = active_runs(api, own_run)[:runs_cap]
    # The slots that another run's plan may name: CI's own, never a release slot (those GitHub is asked about below).
    own = set(slot_names(table)[: len(slot_names(table)) - len(release_slots(table))])
    loads, recent = {}, {}

    def created(run):
        return datetime.datetime.fromisoformat(run["created_at"].replace("Z", "+00:00")) if run.get("created_at") else now

    def of_run(run):
        groups = api(f"runs/{run['id']}/concurrency_groups?per_page=100")["concurrency_groups"]
        return run, groups

    with concurrent.futures.ThreadPoolExecutor(8) as threads:
        answers = list(threads.map(of_run, runs))
    # A trusted run of the last YOUNG seconds with no job on a slot yet may have planned a moment ago: a call more (its
    # jobs), two if so, for the newest READS of them. It then counts by its plan alone, which holds whatever of it GitHub
    # shows already.
    young = sorted((run for run, groups in answers if log is not None and trusted(run) and (now - created(run)).total_seconds() <= YOUNG
                    and not any(g["group_name"].startswith(PREFIX) for g in groups)), key=created, reverse=True)[:reads]
    with concurrent.futures.ThreadPoolExecutor(8) as threads:
        plans = dict(zip((run["id"] for run in young), threads.map(lambda run: planned_of(api, log, run, now, own), young)))
    for run, groups in answers:
        planned = plans.get(run["id"])
        if planned is not None:
            groups = []
        for g in groups:
            for member in g["group_members"]:
                left = minutes.get(member.get("job_name"), UNKNOWN)
                # How long a running job has been at it is not in the answer: half of it is left, on average.
                loads[g["group_name"]] = loads.get(g["group_name"], 0) + (left / 2 if member["status"] == "in_progress" else left)
        for slot, m in (planned or {}).items():
            recent[slot] = recent.get(slot, 0) + m
    # A group that a run's answer names is in use, also when the list of the repository misses it.
    out = {**{name: UNKNOWN for name in names}, **loads}
    for slot, m in recent.items():
        out[slot] = out.get(slot, 0) + m
    # The list of groups in use misses some that are: a plan lends a release slot only when GitHub says it is empty.
    rel = release_slots(table)
    with concurrent.futures.ThreadPoolExecutor(8) as threads:
        for name, members in zip(rel, threads.map(lambda name: api(f"concurrency_groups/{name}?per_page=100")["group_members"], rel)):
            out[name] = sum(minutes.get(m.get("job_name"), UNKNOWN) / (2 if m["status"] == "in_progress" else 1) for m in members)
    return out


def has(only, kind):
    """Whether a run of this kind has a part that runs `only` on some kind: "main" is every kind but a pull request."""
    return only in (None, kind) or only == "main" and kind != "pull_request"


def plan(workflow, event, table, run, occupancy):
    """The slots of a run as {job id: {matrix value: index in slot_names}}. `occupancy`: occupied(), None without an answer."""
    names = slot_names(table)
    rel = release_slots(table)
    own = names[: len(names) - len(rel)]
    busy = occupancy or {}
    jobs = table["jobs"][workflow]
    # A merge group (the merge queue) is a kind of its own: the jobs of a push but the two flake sweeps.
    kind = event if event in ("push", "pull_request", "merge_group") else "nightly"
    # The jobs that this kind of run has come first, then the longest.
    work = sorted(jobs, key=lambda n: (not has(jobs[n].get("only"), kind), -jobs[n]["minutes"]))
    lent = {}
    if event not in PROOF and occupancy is not None and rel:
        # Into each release slot that GitHub says is empty, one short job of this run, the longest of them first.
        short = [n for n in work if has(jobs[n].get("only"), kind) and jobs[n]["minutes"] <= table["lend"]["minutes"]]
        empty = sorted((n for n in rel if busy.get(n) == 0), key=lambda n: (rel.index(n) - run) % len(rel))
        lent = dict(zip(short, empty))
    slots = rel if event in PROOF and rel else own
    chosen = assign([(n, jobs[n]["minutes"]) for n in work if n not in lent], {n: busy.get(n, 0) for n in slots}, run)
    chosen.update(lent)
    out = {}
    for name, slot in chosen.items():
        out.setdefault(jobs[name]["job"], {})[jobs[name]["value"]] = names.index(slot)
    return out


def planned(workflow, event, table, slots, skip=()):
    """{slot: minutes} of the jobs of `slots` (a plan) that this run starts: of its kind, and not left out (`skip`, job ids)."""
    names, jobs = slot_names(table), table["jobs"][workflow]
    kind = event if event in ("push", "pull_request", "merge_group") else "nightly"
    out = {}
    for name, job in jobs.items():
        index = slots.get(job["job"], {}).get(job["value"])
        if index is not None and has(job.get("only"), kind) and job["job"] not in skip:
            out[names[index]] = round(out.get(names[index], 0) + job["minutes"] + GAP, 2)
    return out


def gh_log(job_id):
    """The log of a job of this repository, '' without one (the API answers with a link to it)."""
    try:
        request = urllib.request.Request(f"https://api.github.com/repos/{os.environ['REPO']}/actions/jobs/{job_id}/logs")
        # Not to the storage that the link points at: it takes no token.
        request.add_unredirected_header("Authorization", f"Bearer {os.environ.get('GH_TOKEN', '')}")
        with urllib.request.urlopen(request, timeout=20) as answer:
            return answer.read(LOG_BYTES).decode("utf-8", "replace")
    except Exception:  # a log is only a hint: a refusal, a timeout, a body cut off (IncompleteRead) is no plan
        return ""


def gh_api(path):
    done = subprocess.run(["gh", "api", f"repos/{os.environ['REPO']}/actions/{path}"], capture_output=True, text=True, timeout=20)
    if done.returncode and path.startswith("concurrency_groups/") and "HTTP 404" in done.stderr:
        return {"group_members": []}  # a group without jobs
    done.check_returncode()
    return json.loads(done.stdout)


def plan_run(workflow, table):
    if table.get("unlimited"):
        # Each job has a group of its own (SUFFIX): no slot to choose, no API call.
        print("::notice title=CI slots::unlimited mode (runner-slots.json): each job takes a group of its own; only GitHub's limit for the organization holds.", file=sys.stderr)
        print("planned: {}", file=sys.stderr)
        print("slots={}")
        return
    run = int(os.environ["GITHUB_RUN_ID"])
    try:
        left = json.loads(subprocess.run(["gh", "api", "rate_limit"], check=True, capture_output=True, text=True, timeout=20).stdout)
        core = left["resources"]["core"]
        print(f"API calls of the token: {core.get('remaining')} of {core.get('limit')} an hour left", file=sys.stderr)
        if core["remaining"] < CALLS:
            raise ValueError("few API calls are left")
        # A token of 1,000 calls an hour (not Enterprise Cloud's 15,000): the 10 oldest runs and one plan of a moment ago.
        low = core.get("limit", 0) <= 1000
        occupancy = occupied(gh_api, table, run, gh_log, runs_cap=LOW_RUNS if low else RUNS, reads=1 if low else READS)
    except Exception as error:  # whatever went wrong, the run plans: an even spread, never a red `changes`
        print(f"::notice title=CI slots::GitHub did not say which slots are in use ({type(error).__name__}: {str(error)[:200]}); the jobs are spread evenly.", file=sys.stderr)
        occupancy = None
    slots = plan(workflow, os.environ["GITHUB_EVENT_NAME"], table, run, occupancy)
    names = slot_names(table)
    count = {}
    for values in slots.values():
        for index in values.values():
            count[names[index]] = count.get(names[index], 0) + 1
    print(f"in use: {json.dumps(occupancy)}", file=sys.stderr)
    print(f"jobs per slot: {json.dumps(count)}", file=sys.stderr)
    # For the plans of the next moments (occupied() reads this line): the minutes that this run puts on each slot.
    try:
        skip = json.loads(os.environ.get("SKIP") or "[]")
    except ValueError:
        skip = []
    print("planned: " + json.dumps(planned(workflow, os.environ["GITHUB_EVENT_NAME"], table, slots, skip), separators=(",", ":")), file=sys.stderr)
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


BLOCKS = ("jobs:\n  a:\n    runs-on: ubuntu-latest\n    concurrency:\n      # one slot\n      group: rb-ci-01" + SUFFIX + "\n      queue: max\n"
          "    timeout-minutes: 5\n  b:\n    concurrency:\n      group: rb-misc-release\n      queue: max\n")
BLOCKS_MARKED = ("jobs:\n  a:\n    runs-on: ubuntu-latest\n" + MARK + "    concurrency:\n" + MARK + "      # one slot\n" + MARK
                 + "      group: rb-ci-01" + SUFFIX + "\n" + MARK + "      queue: max\n    timeout-minutes: 5\n  b:\n    concurrency:\n"
                 "      group: rb-misc-release\n      queue: max\n")


def selftest():
    import yaml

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
    # The answers that list the runs that are not done: {workflow: {status: [run]}}.
    active = lambda runs: {f"workflows/{w}/runs?status={st}&per_page=100": {"workflow_runs": runs.get(w, {}).get(st, [])} for w in FILES for st in STATUSES}

    def race(read_plans):
        """Three runs plan within one minute (20:43:39, 20:44:13, 20:44:49 on 2026-12-15), each before GitHub lists the
        jobs of the ones before it in their groups. The slots that each takes, by run."""
        wide = {**table, "own": 12}
        now = datetime.datetime(2026, 12, 15, 20, 45, tzinfo=datetime.timezone.utc)
        done, logs, taken = [], {}, {}
        for run, ended in ((101, "20:43:40"), (102, "20:44:14"), (103, "20:44:50")):
            answers = {"concurrency_groups?per_page=100": {"total_count": 0, "concurrency_groups": []},
                       **active({"dart-ci.yaml": {"in_progress": [{"id": r, "created_at": "2026-12-15T20:41:00Z", "event": "merge_group"} for r, _ in done]}})}
            for r, end in done:
                answers[f"runs/{r}/concurrency_groups?per_page=100"] = {"concurrency_groups": []}
                answers[f"runs/{r}/jobs?per_page=100"] = {"jobs": [{"id": r * 10, "name": "changes (does Windows need to run?)", "completed_at": f"2026-12-15T{end}Z"}]}
            slots = plan("dart-ci.yaml", "merge_group", wide, run, occupied(api(answers), wide, run, logs.get if read_plans else None, now))
            mine = planned("dart-ci.yaml", "merge_group", wide, slots)
            logs[run * 10] = "2026-12-15T" + ended + ".1Z planned: " + json.dumps(mine)
            taken[run] = set(mine)
            done.append((run, ended))
        return taken

    disjoint = lambda taken: all(not (taken[a] & taken[b]) for a in taken for b in taken if a < b)

    def read(line, **run):
        """What a plan makes of one other run (a merge group's unless `run` says else) that logged `line` 30 s ago."""
        other = {"id": 7, "created_at": "2026-12-15T20:41:00Z", "event": "merge_group", **run}
        answers = {"concurrency_groups?per_page=100": {"total_count": 0, "concurrency_groups": []}, **active({"dart-ci.yaml": {"in_progress": [other]}}),
                   "runs/7/concurrency_groups?per_page=100": {"concurrency_groups": []},
                   "runs/7/jobs?per_page=100": {"jobs": [{"id": 70, "name": "changes (does Windows need to run?)", "completed_at": "2026-12-15T20:44:30Z"}]}}
        now = datetime.datetime(2026, 12, 15, 20, 45, tzinfo=datetime.timezone.utc)
        return occupied(api(answers), table, 9, {70: "2026-12-15T20:44:29.1Z planned: " + line}.get, now)

    repo = {"full_name": "o/r"}

    def cut_off():
        real = urllib.request.urlopen

        def broken(*args, **kwargs):
            raise http.client.IncompleteRead(b"partial")

        urllib.request.urlopen = broken
        try:
            return gh_log(1) == ""
        finally:
            urllib.request.urlopen = real
    answers = {
        "concurrency_groups?per_page=100": {"total_count": 101, "concurrency_groups": [{"group_name": "rb-ci-01"}, {"group_name": "rb-ci-02"}]},
        "concurrency_groups?per_page=100&page=2": {"concurrency_groups": [{"group_name": "rb-full-1"}]},
        **active({"dart-ci.yaml": {"in_progress": [{"id": 1}, {"id": 9}]}, "flutter-ci.yaml": {"pending": [{"id": 3}]}}),
        "runs/1/concurrency_groups?per_page=100": {"concurrency_groups": [{"group_name": "rb-ci-01", "group_members": [member("t (2)", "in_progress"), member("q")]}]},
        "runs/3/concurrency_groups?per_page=100": {"concurrency_groups": [{"group_name": "rb-ci-01", "group_members": [member("e (a b)")]}]},
    }
    pull = lambda occupancy, run=0: plan("dart-ci.yaml", "pull_request", table, run, occupancy)
    foreign = lambda w, name, where="jobs": foreign_problems({w: {"jobs": {"j": {"concurrency": {"group": name}}}} if where == "jobs" else {"concurrency": {"group": name}, "jobs": {}}})
    gates = lambda *jobs: gate_problems({w: {"jobs": {j: {"concurrency": {"group": g}} for x, j, g in jobs if x == w}} for w, _, _ in jobs})
    route = {"jobs": {"r": {"concurrency": {"group": "${{ startsWith(github.workflow, 'Agent') && 'rb-agent' || 'rb-tiny' }}"}}}}
    call = {"jobs": {"route": {"uses": "./.github/workflows/route.yaml"}}}
    proof_group = "${{ (github.event_name == 'schedule' || github.event_name == 'workflow_dispatch') && 'rb-release-full' || 'rb-full' }}"
    lend = {**table, "own": 5, "release": 2, "lend": {"minutes": 4, "timeout": 20}}
    lent = lambda occupancy: plan("dart-ci.yaml", "pull_request", lend, 0, occupancy)
    flows_lend = lambda: {w: {"jobs": {j: {**v, **({"concurrency": {"group": group(j, k, lend), "queue": "max"}} if "concurrency" in v else {})}
                                         for j, v in flows()[w]["jobs"].items() for k in [{"t": "shard", "e": "leg"}.get(j)]}} for w in flows()}

    def capped(limit):
        w = flows_lend()
        for jobs in w.values():
            for j, v in jobs["jobs"].items():
                if "concurrency" in v:
                    v["timeout-minutes"] = timeout(j, {"t": "shard", "e": "leg"}.get(j), lend, limit)
        return w if limit == "30" else w["dart-ci.yaml"]

    bound_of = lambda w: int(LENT.fullmatch(w["jobs"]["t"]["timeout-minutes"])[1])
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
        ("a group that a run names but the list of the repository misses", occupied(api({**answers, "runs/3/concurrency_groups?per_page=100": {"concurrency_groups": [{"group_name": "rb-ci-03", "group_members": [member("e (a b)")]}]}}), table, 9)["rb-ci-03"] == 5),
        ("every run that is not done, not only the oldest", occupied(api({**answers, **active({"dart-ci.yaml": {"in_progress": [{"id": i} for i in range(20, 40)], "queued": [{"id": 1}]}}), **{f"runs/{i}/concurrency_groups?per_page=100": {"concurrency_groups": [{"group_name": "rb-ci-02", "group_members": [member("q")]}]} for i in range(20, 40)}}), table, 9)["rb-ci-02"] == 20 * 3),
        ("three plans in one minute that read the plans before them take other slots", disjoint(race(True))),
        ("without them they take the same", not disjoint(race(False))),
        ("a log cut off is no log, and no failure", cut_off()),
        ("a plan of another run counts", read('{"rb-ci-02": 7.5}') == {"rb-ci-02": 7.5}),
        ("deep nesting is no plan, and no failure", read('{"rb-ci-01": ' + "[" * 2000 + "]" * 2000 + "}") == {}),
        ("a huge number is none", read('{"rb-ci-01": 1' + "0" * 400 + ', "rb-ci-02": 1.5}') == {}),
        ("nor NaN, a negative, a bool, a string, more than 360", all(read('{"rb-ci-01": %s}' % v) == {} for v in ("NaN", "-1", "true", '"5"', "361", "Infinity"))),
        ("nor a slot that is not CI's", read('{"rb-full-1": 5}') == {} and read('{"rb-ci-01": 5, "x": 1}') == {}),
        ("nor a list", read("[1]") == {} and read("{}") == {}),
        ("nor a line of more than 4 KB", read('{"rb-ci-01": 1' + " " * 5000 + "}") == {}),
        ("a fork's pull request is not read", read('{"rb-ci-02": 7.5}', event="pull_request", head_repository={"full_name": "f/r"}, repository=repo) == {}),
        ("one from a branch of the repository is", read('{"rb-ci-02": 7.5}', event="pull_request", head_repository=repo, repository=repo) == {"rb-ci-02": 7.5}),
        ("nor a run of another event", read('{"rb-ci-02": 7.5}', event="issue_comment") == {}),
        ("a plan logs only the jobs that its run starts", planned("dart-ci.yaml", "pull_request", table, {"t": {"1": 0, "2": 1}, "q": {"": 2}, "night": {"": 2}}, ["t"]) == {"rb-ci-03": 3.25}),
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
        ("a proof run takes a group of its own", outside_problems({"dart-full.yaml": {"jobs": {"cov": {"concurrency": {"group": proof_group}}}}, "n.yaml": {"on": {"schedule": []}, "jobs": {"n": {"concurrency": {"group": "rb-full"}}}}}) == []),
        ("a proof run in the group of background work", outside_problems({"dart-full.yaml": {"jobs": {"cov": {"concurrency": {"group": "rb-full"}}}}, "n.yaml": {"on": {"schedule": []}, "jobs": {"n": {"concurrency": {"group": "rb-full"}}}}}) != []),
        ("long work that only a dispatch starts, in the group of a proof run", outside_problems({"dart-full.yaml": {"jobs": {"cov": {"concurrency": {"group": proof_group}}}}, "perf.yaml": {"on": {"workflow_dispatch": {}}, "jobs": {"p": {"timeout-minutes": 360, "concurrency": {"group": "rb-release-full"}}}}}) != []),
        ("long push work in the group of a proof run", side(**{"cache.yaml": {"on": {"push": {}}, "jobs": {"c": {"concurrency": {"group": "rb-full"}}}}}) != []),
        ("short push work may share", side(**{"cache.yaml": {"on": {"push": {}}, "jobs": {"c": {"timeout-minutes": 10, "concurrency": {"group": "rb-full"}}}}}) == []),
        ("a short job that anyone can start may not", side(**{"pr.yaml": {"on": {"pull_request": {}}, "jobs": {"c": {"timeout-minutes": 5, "concurrency": {"group": "rb-full"}}}}}) != []),
        ("a proof run takes only the release slots", {i for v in plan("dart-ci.yaml", "schedule", lend, 0, {}).values() for i in v.values()} <= {3, 4}),
        ("a dispatch too", {i for v in plan("dart-ci.yaml", "workflow_dispatch", lend, 1, None).values() for i in v.values()} <= {3, 4}),
        ("a pull request lends each empty release slot one short job", lent({"rb-ci-04": 0, "rb-ci-05": 0}) == {"t": {"1": 0, "2": 3}, "q": {"": 4}, "night": {"": 1}}),
        ("not a busy one", lent({"rb-ci-04": 5, "rb-ci-05": 0}) == {"t": {"1": 0, "2": 4}, "q": {"": 1}, "night": {"": 2}}),
        ("nor one that GitHub said nothing of", lent({}) == plan("dart-ci.yaml", "pull_request", lend, 0, {})),
        ("no answer: no lending", all(i < 3 for v in plan("dart-ci.yaml", "pull_request", lend, 0, None).values() for i in v.values())),
        ("a long job is never lent", lent({"rb-ci-04": 0, "rb-ci-05": 0})["t"]["1"] < 3),
        ("the release slots in use", occupied(api({**answers, "concurrency_groups/rb-ci-04?per_page=100": {"group_members": [member("q", "in_progress")]}, "concurrency_groups/rb-ci-05?per_page=100": {"group_members": []}}), lend, 9)
         == {"rb-ci-01": 10, "rb-ci-02": UNKNOWN, "rb-full-1": UNKNOWN, "rb-ci-04": 1.5, "rb-ci-05": 0}),
        ("the cap of a lent job, as written", check(capped("30"), lend) == []),
        ("a job on a release slot without the cap", any("the timeout of t" in p for p in check(flows_lend(), lend))),
        ("the cap keeps the timeout its author wrote", original(timeout("t", "shard", lend, "matrix.timeout")) == "matrix.timeout" and original("${{ matrix.timeout }}") == "matrix.timeout"),
        ("a lent job's cap is short", outside_problems({"dart-ci.yaml": capped("120")}) == [] and bound_of(capped("120")) == 20),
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
        # Unlimited mode: which groups lose their throttle, which stay, and the timeouts a job's author wrote.
        ("unlimited mode lifts the throttle groups", throttled({"x.yaml": {"jobs": {
            "commits": {"concurrency": {"group": "rb-misc-commits"}}, "tiny": {"concurrency": {"group": "${{ format('rb-tiny-changes{0}', '-2') }}"}},
            "full": {"concurrency": {"group": proof_group}}, "mac": {"concurrency": {"group": "rb-mac-misc-1"}},
            "release": {"concurrency": {"group": "rb-misc-release"}}, "gate": {"concurrency": {"group": "rb-release-gate-dart"}},
            "agent": {"concurrency": {"group": "rb-agent"}}, "self": {"concurrency": {"group": "rb-mac-flutter-full-${{ matrix.n }}"}},
            "slot": {"concurrency": {"group": "rb-ci-01"}}, "other": {"concurrency": {"group": "something-else"}}}}})
         == {"x.yaml": ["commits", "tiny", "full", "mac"]}),
        ("the reports that open issues keep their shared group", throttled({"ci-main-red.yaml": {"jobs": {"report": {"concurrency": {"group": "rb-tiny-conclusion"}}}},
                                                                            "flake-sweep-report.yaml": {"jobs": {"report": {"concurrency": {"group": "rb-full"}}}}}) == {}),
        ("a group of a job's own shares nothing with a proof run", outside_problems({"dart-full.yaml": {"jobs": {"cov": {"concurrency": {"group": "rb-full" + SUFFIX}}}}, "pr.yaml": {"on": {"pull_request": {}}, "jobs": {"c": {"concurrency": {"group": "rb-full" + SUFFIX}}}}}) == []),
        ("without the suffix it does", outside_problems({"dart-full.yaml": {"jobs": {"cov": {"concurrency": {"group": "rb-full"}}}}, "pr.yaml": {"on": {"pull_request": {}}, "jobs": {"c": {"concurrency": {"group": "rb-full"}}}}}) != []),
        ("unlimited mode comments out a block with the suffix, and only that one", marked(BLOCKS) == BLOCKS_MARKED and unmarked(BLOCKS_MARKED) == BLOCKS),
        ("as GitHub reads it, unlimited mode leaves no group of a job's own and no github.job", collision_problems({"w.yaml": yaml.safe_load(marked(BLOCKS))}, True) == []),
        ("a group with github.job is flagged: the jobs of a run would share it", any("github.job" in p for p in collision_problems({"w.yaml": yaml.safe_load(BLOCKS)}, False))),
        ("in unlimited mode a shared throttle group of ours is flagged, a kept one is not",
         collision_problems({"w.yaml": {"jobs": {"t": {"concurrency": {"group": "rb-tiny-changes"}}}}}, True) != []
         and collision_problems({"ci-main-red.yaml": {"jobs": {"report": {"concurrency": {"group": "rb-tiny-conclusion"}}}}, "r.yaml": {"jobs": {"r": {"concurrency": {"group": "rb-misc-release"}}}}}, True) == []),
        ("a block without the suffix (a release, a gate, the Mac, a report) stays", marked(BLOCKS.replace(SUFFIX, "")) == BLOCKS.replace(SUFFIX, "")),
        ("unlimited mode keeps the timeout its author wrote", original_text(timeout("t", "shard", lend, "30")) == "30" and original_text(timeout("t", "shard", lend, "matrix.timeout")) == "${{ matrix.timeout }}" and original_text("45") == "45"),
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
    problems += [f"selftest: {name}" for name in selftest()] + pool(every)[1] + check(every, table) + gate_problems(every) + outside_problems(every, table) + foreign_problems(every) + mark_problems(table)
    problems += collision_problems(raw_load(), bool(table.get("unlimited")))
    print("\n".join("FAIL " + p for p in problems) or f"{sum(map(len, table['jobs'].values()))} jobs on {len(slot_names(table))} slots")
    if problems:
        print("To fix a group: python3 .github/runner_slots.py --write")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
